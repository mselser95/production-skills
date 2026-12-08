#!/usr/bin/env bash
# service-ruby-check.sh [--manifest] [unit-dir]: hermetic static check of the Ruby service template (bash +
# python3, no Ruby, no docker, no network, about a second). Default dir: the module's template/, or the
# directory above scripts/ when assembled. Prints `FAIL <rule>: <why>` per violation and
# `service-ruby-check: ok|FAIL n`. Every rule PARSES its file (Gemfile line grammar, Gemfile.lock sections,
# Dockerfile instructions, Makefile targets, YAML-ish files by line) and ALLOWLISTS; none greps one spelling.
#
# Rules:
#   files            required files exist (and the unit dir listing holds no stray top-level entry; a .git entry is the repository)
#   ruby-version     .ruby-version == Gemfile `ruby` == Gemfile.lock RUBY VERSION == image.lock tag major.minor
#   gemfile-grammar  the Gemfile holds only: source rubygems.org, ruby 'X.Y.Z', group/end, gem 'n', 'X.Y.Z' [pins only]
#   gemfile-deps     required gems present; forbidden gems absent (rails family, sinatra, pry, byebug, mutant ...)
#   lock-sources     the lock has one GEM section from rubygems.org, no GIT / PATH / PLUGIN sections
#   lock-platforms   PLATFORMS is exactly {aarch64-linux-gnu, x86_64-linux-gnu}
#   lock-checksums   a CHECKSUMS section covers every locked spec with a sha256, no extras
#   lock-bundler     BUNDLED WITH equals BUNDLER_VERSION in image.lock (a lower version makes Bundler switch to it and ignore CHECKSUMS)
#   lock-match       every Gemfile pin equals the locked version, every DEPENDENCIES entry is a Gemfile gem
#   bundle-config    .bundle/config keys allowlisted (BUNDLE_PATH is NOT one: a local value beats the gate's env and defeats the gem cache); BUNDLE_FROZEN true; no BUNDLE_WITHOUT / mirror in dev
#   magic-comment    `# frozen_string_literal: true` is the first line of every Ruby file
#   image-digest     image.lock holds exactly RUBY_BUILD_IMAGE and RUBY_IMAGE, each name@sha256:<64 hex>
#   dockerfile       every FROM digest-pinned or an ARG fed from image.lock; frozen + without-dev install;
#                    last stage non-root numeric USER; HEALTHCHECK; CMD runs puma; no ADD, no `COPY . .`
#   make-targets     required targets defined with a real recipe; no `-` / `|| true` recipe lines
#   zones            core/orchestration/shell dirs hold Ruby files; boundary gate + check-fast wiring
#   env-one-place    ENV is referenced (code, not comments/strings) in exactly lib/svc/shell/config.rb
#   lint-config      .rubocop.yml has the extensions, NewCops, target version; Steepfile is strict
#   coverage-floor   gates/coverage_floor.rb holds LINE >= 90 and BRANCH >= 80; coverage.rb uses them; test_helper.rb never names SimpleCov
#   observability    metric names svc_*, span names svc.*, both manifests non-empty and well formed
#   config-docs      every variable config.rb reads is documented in README.md and .env-free
#   secrets          no private-key block or token-looking line in the tree
#   pinned-infra     Makefile, unit.mk, Dockerfile, gates/*, the workflow, lint/type/coverage configs, .bundle/config, .ruby-version,
#                    image.lock are PINNED BY sha256 (update: bash gates/unit-check.sh --write-pins); slot-free; workflow required
#                    unless the unit sits under a monorepo root
#   build-outputs    tracked (or, outside git, present) vendor/, coverage/, .steep/, .advisory-db/, tmp/, log/ fail
#   build-files      the DISCOVERED build-relevant file set equals the pinned list (extra nested configs fail)
#   build-argv       Makefile/unit.mk/Dockerfile/gate commands match a pinned argv allowlist; `||`, swallowed failures fail
#   container-cleanup every gates/*.sh that runs `docker run` has a --cidfile in a private mktemp dir that no -v mounts, removes the container
#                    by the validated 64-hex id (never by name) on EXIT, INT and TERM, and `rm -rf`s only its own mktemp path
#   suppression      NO suppression marker anywhere in lib/ test/ sig/ config/ Gemfile (raw text scan, no lexing: a superset of comments)
#   closed-world     EVERY file of the unit (git-tracked + unignored, else the whole tree) is in a named class; symlinks, special files,
#                    undecodable or binary files, and anything under vendor/ coverage/ .steep/ test/minitest/ fail
#   sig-stubs        .rbs top-level declarations only Svc/Rack/OpenTelemetry (no `class Integer`), `untyped` counts ratcheted
#   zone-graph       second signal next to the Ripper gate (raw lines, comments blanked): require_relative literals, no reflection/ENV in pure zones;
#                    the PARSER rules (zones, purity allowlist, comments, test sources) live in gates/boundary.rb and run in the unit gate
#   alert-rules      (only when observability/alerts/*.rules.yml exists) sibling test, image.lock with prometheus.image/tag/digest (sha256 + 64 hex), RUNBOOK.md with a ## heading per alert matching its runbook annotation
#   workflow         (only when the unit ships one) minimal permissions, SHA-pinned uses, paths filter, no swallowed failure,
#                    no `schedule:` or `cron:` trigger (no scheduled workflows: `make audit-update audit` runs in the verify job)
#   module-json      (only with --manifest) module.json is valid JSON without duplicate keys and consistent
set -uo pipefail
manifest=0; dir=""; mode=check
for a in "$@"; do case "$a" in --manifest) manifest=1 ;; --print-pins) mode="print" ;; --write-pins) mode="write" ;; *) dir="$a" ;; esac; done
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [ -n "$dir" ]; then d="$dir"; elif [ -d "$here/template" ]; then d="$here/template"; else d="$here"; fi
d="$(cd "$d" && pwd)"
modjson=""; [ -f "$here/module.json" ] && modjson="$here/module.json"
exec python3 -I -B - "$d" "$manifest" "$modjson" "$mode" "${BASH_SOURCE[0]}" <<'PYEOF'
import json, os, re, sys

root, manifest, modjson, mode, selfpath = sys.argv[1], sys.argv[2] == "1", sys.argv[3], sys.argv[4], sys.argv[5]
import hashlib
fails = []
def fail(rule, why): fails.append("FAIL %s: %s" % (rule, why))
def read(rel):
    try:
        with open(os.path.join(root, rel), encoding="utf-8") as f: return f.read()
    except (OSError, UnicodeDecodeError): return None

REQUIRED = ["Gemfile", "Gemfile.lock", ".ruby-version", ".bundle/config", ".rubocop.yml", "Steepfile", "Makefile", "unit.mk",
            "Dockerfile", "image.lock", "production.yaml", "README.md", "config.ru", "config/puma.rb", "gates/boundary.rb",
            "gates/in-ruby.sh", "gates/image-lock.sh", "gates/live.sh", "gates/unit-check.sh", "gates/run_tests.rb", "gates/child_run.rb", "gates/coverage.rb", "gates/coverage_floor.rb", "gates/test_allowlist.rb", "test/support/sandbox.rb", "test/support/suites.rb", "test/support/mutant_driver.rb", "test/support/boundary_driver.rb", "test/support/puma_slow.rb", "test/support/slow.ru", "observability/emitted-metrics.yaml", "observability/spans.yaml",
            "sig/svc.rbs", "test/test_helper.rb", ".gitignore", ".dockerignore"]
for r in REQUIRED:
    if read(r) is None: fail("files", "missing %s" % r)
TOP = {".git", "Gemfile", "Gemfile.lock", ".ruby-version", ".bundle", ".rubocop.yml", "Steepfile", "Makefile", "unit.mk", "Dockerfile",
       "image.lock", "production.yaml", "README.md", "config.ru", "config", "gates", "observability", "sig", "test", "lib",
       ".gitignore", ".dockerignore", "scripts", "ci", "docs", "registries", "verification", "regressions", "benchmarks",
       "AGENTS.md", "CODEOWNERS", ".prod", ".github", "bin", "vendor", "coverage", ".steep", ".advisory-db", "module.json", "template", "Rakefile"}
for e in sorted(os.listdir(root)):
    if e not in TOP: fail("files", "unexpected top-level entry %s (allowlist)" % e)


# ---- helpers for the discovery rules
def code_lines(src):
    """Raw lines with FULL-LINE comments blanked. No lexing of quotes, heredocs or %-literals: this is only the hermetic
    second signal; the authoritative parser rules are gates/boundary.rb (Ripper), which runs in the unit gate."""
    return "\n".join("" if ln.lstrip().startswith("#") else ln for ln in src.split("\n"))

# ---- pinned-infrastructure: files nobody edits are pinned by sha256 (parsers are NOT the control for them)
INFRA = [".bundle/config", ".dockerignore", ".gitignore", ".rubocop.yml", ".ruby-version", "Dockerfile", "Makefile", "Steepfile", "image.lock",
         "unit.mk", "config.ru", "config/puma.rb", "gates/boundary.rb", "gates/child_run.rb", "gates/coverage.rb", "gates/coverage_floor.rb", "gates/image-lock.sh", "gates/in-ruby.sh", "gates/live.sh", "gates/run_tests.rb", "gates/test_allowlist.rb",
         "test/support/sandbox.rb", "test/support/suites.rb", "test/support/mutant_driver.rb", "test/support/boundary_driver.rb", "test/support/puma_slow.rb", "test/support/slow.ru"]
WORKFLOW = ".github/workflows/ruby-unit.yml"
def sha(rel):
    try:
        with open(os.path.join(root, rel), "rb") as f: return hashlib.sha256(f.read()).hexdigest()
    except OSError: return None
# PINS-BEGIN
PINS = {
    ".bundle/config": "85965b5630d46dde45d8aa138ba8faee97fa6d8a490e1ec7fb1c4569c62cd0cb",
    ".dockerignore": "186341b2045c5fe13a54c6263175b81fb99e936b73c9a01a3cc9359e145d51df",
    ".github/workflows/ruby-unit.yml": "3fc8abbf6604be87fa3fe953759163794440c2373e2971f9abf5847fa6a5d0e8",
    ".gitignore": "d42f99abdd19051fce0baa7b58d9273c9fafe04ad05346529a475288d2f8476b",
    ".rubocop.yml": "0941af9b3678bfa1066d378c04e9726c677e8f2ae5ef6dfd910d17b7ee79515d",
    ".ruby-version": "5e6d0de69c342ec48070e2bdd9c68fe4c7ae9d59a01d1e3d5ddbff022da32828",
    "Dockerfile": "41c915b3dd5f1f12b23ca9a97317c462be482351f5b8dc4b30da769bd684fe39",
    "Makefile": "9e35b7ca1dff2974e6339c3c426a19a445bece055e232891f1d8a4aa3be96a0f",
    "Steepfile": "c118338844281e8b8b722d4da8b07a2e16da3cc0e5603fcbfe9de79e8249554a",
    "config.ru": "f4f36eed77be529866f6ad1c65f45eb9beef49dd515d3aae609f2b4b302a88d8",
    "config/puma.rb": "4daec400d4b3793366e8afcf8b645b63fa84110113fda83e4b3fc817e21c6049",
    "gates/boundary.rb": "e3abab0a1c476351887601f873c7e4acebc120e09188c7ad9e2f27f989a71ac1",
    "gates/child_run.rb": "87857c32adaa06cff44e86d895efc09960ccbdac95a06bfbd2172639556278ca",
    "gates/coverage.rb": "ad92dfddded6e83a3ba9515686bd7ab2cb5e94d28210f8ea46cca649cc799418",
    "gates/coverage_floor.rb": "efacbf606a4b401028289eb6715cec107d72c797d2239a200fc1f84156c19fe3",
    "gates/image-lock.sh": "69f16b35807625a07fb1a5bc90d77e485ba37f917c9e1f0e244a7caedc0c9c30",
    "gates/in-ruby.sh": "55b8d480fe25a98b0229c92c8a8efca7db7cd6acd4f1332489b8cc16c54da193",
    "gates/live.sh": "64dd94a157834788ed119e025e720c1c52c21d5e85241b6a5e72850d8679cf2f",
    "gates/run_tests.rb": "7364705e96060f8171ff2e4f35768de9b05a8e06ee1adb51a07936040fb761c1",
    "gates/test_allowlist.rb": "4c2b8957a62add4df168b875cb1755cdd23dfb20c6195da36d9573bee0ae977f",
    "image.lock": "455b392d6a35f048813a7e897f031ef8b630b04ad142b095a97933a4c169e456",
    "test/support/boundary_driver.rb": "42c3bdfb894e1a166c9a5d768cd1758650f48a63daa61911173540e484191ca1",
    "test/support/mutant_driver.rb": "0eb2783ab6663a3089b83feb019377c2242f54cc934b2fe675ffca625194fb42",
    "test/support/puma_slow.rb": "3170375727d6b51ee76844738d1194d7279698d77d095f00611d3b5b501f766d",
    "test/support/sandbox.rb": "d67c1b017970043943cfbdd6adcab555ebedfa2698109cab2113318f8a77763f",
    "test/support/slow.ru": "f48cca98934e4dc112288217299db0ff619b1eed5d393427c643e25449a844ef",
    "test/support/suites.rb": "d79ec44d5153d8883acd087f3e47a732f76337ab08d7b5121586c5bc2dd9f640",
    "unit.mk": "8f0a84731901cfdde10f788588b66a49a40d3f43b2ff477b7e97a1ee76abb64b",
}
# PINS-END
if mode in ("print", "write"):
    new = {r: sha(r) for r in INFRA + [WORKFLOW] if sha(r)}
    block = "PINS = {\n" + "".join('    "%s": "%s",\n' % (k, new[k]) for k in sorted(new)) + "}\n"
    if mode == "print": sys.stdout.write(block); sys.exit(0)
    targets = [selfpath]
    mod_template = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(selfpath))), "template", "gates", "unit-check.sh")
    if os.path.isfile(mod_template): targets.append(mod_template)
    for t in targets:
        txt = open(t, encoding="utf-8").read()
        a, b = txt.index("# PINS-BEGIN\n") + len("# PINS-BEGIN\n"), txt.index("# PINS-END")
        open(t, "w", encoding="utf-8").write(txt[:a] + block + txt[b:])
    print("pins written to %s" % ", ".join(targets)); sys.exit(0)
def ancestor_workflow():
    # monorepo layout: the ONE workflow copy is placed at the repository root, up to three levels above the unit
    p = os.path.abspath(root)
    for _ in range(3):
        p = os.path.dirname(p)
        f = os.path.join(p, WORKFLOW)
        if os.path.isfile(f): return f
    return None
for rel in INFRA + [WORKFLOW]:
    path = os.path.join(root, rel)
    got = sha(rel)
    if got is None and rel == WORKFLOW and ancestor_workflow():
        path = ancestor_workflow()
        with open(path, "rb") as f: got = hashlib.sha256(f.read()).hexdigest()
    if got is None:
        fail("pinned-infra", "%s is missing (pinned infrastructure)" % rel); continue
    if re.search(rb"<[A-Z][A-Z0-9_]*>", open(path, "rb").read()): fail("pinned-infra", "%s holds a slot token (pinned files must be slot-free so the pin holds in every assembled unit)" % rel)
    if PINS.get(rel) != got: fail("pinned-infra", "%s changed: pinned infrastructure: change the template and update the pin in the same change (bash gates/unit-check.sh --write-pins)" % rel)
for rel in sorted(set(PINS) - set(INFRA + [WORKFLOW])): fail("pinned-infra", "stale pin for %s" % rel)

# ---- build-outputs: tracked or shipped build outputs and caches are escapes
OUT = ["vendor", "coverage", ".steep", ".advisory-db", ".bundle/ruby", "tmp", "log"]
def tracked(rel):
    import subprocess
    try:
        top = subprocess.run(["git", "-C", root, "rev-parse", "--show-toplevel"], capture_output=True, text=True, timeout=5)
        if top.returncode != 0: return None
        r = subprocess.run(["git", "-C", root, "ls-files", "--", rel], capture_output=True, text=True, timeout=10)
        return [x for x in r.stdout.splitlines() if x]
    except (OSError, subprocess.SubprocessError): return None
for rel in OUT:
    if not os.path.exists(os.path.join(root, rel)): continue
    t = tracked(rel)
    if t is None: fail("build-outputs", "%s exists in a tree that is not a git work tree (an archive or assembled copy must not carry build outputs)" % rel)
    elif t: fail("build-outputs", "%d tracked file(s) under %s (build outputs and caches are never committed)" % (len(t), rel))

# ---- closed-world: every file the build or the gates could read is in a named class; the skip list and the "a tracked file
# here fails" list are the same list (SKIP / OUT). Symlinks, special files and undecodable or binary files FAIL, never read as empty.
import stat, subprocess
def universe():
    try:
        r = subprocess.run(["git", "-C", root, "ls-files", "-co", "--exclude-standard", "-z"], capture_output=True, timeout=20)
        if r.returncode == 0 and subprocess.run(["git", "-C", root, "rev-parse", "--is-inside-work-tree"], capture_output=True, text=True, timeout=5).stdout.strip() == "true":
            return sorted(x for x in r.stdout.decode("utf-8", "replace").split("\0") if x), True
    except (OSError, subprocess.SubprocessError): pass
    out = []
    for dp, dn, fn in os.walk(root):
        keep = []
        for x in dn:
            if dp == root and x in (".git", "vendor", "coverage", ".steep", ".advisory-db"): continue   # build-outputs reports the top-level ones; deeper ones are walked and fail the class check
            if os.path.islink(os.path.join(dp, x)): out.append(os.path.relpath(os.path.join(dp, x), root))
            else: keep.append(x)
        dn[:] = keep
        out += [os.path.relpath(os.path.join(dp, f), root) for f in fn]
    return sorted(out), False
CLASSES = [re.compile(x) for x in (
    r"(Gemfile|Gemfile\.lock|Steepfile|production\.yaml|README\.md|image\.lock|\.ruby-version|Makefile|unit\.mk|Dockerfile|\.dockerignore|\.gitignore|\.rubocop\.yml|\.bundle/config|config\.ru|config/puma\.rb|AGENTS\.md|CODEOWNERS)",
    r"gates/[a-z_-]+\.(rb|sh)", r"\.github/(CODEOWNERS|workflows/ruby-unit\.yml)",
    r"lib/svc\.rb|lib/svc/(core|orchestration|shell)/[a-z0-9_]+\.rb", r"sig/svc\.rbs|sig/stubs/[a-z0-9_]+\.rbs",
    r"test/test_helper\.rb|test/(unit|contract|architecture)/test_[a-z0-9_]+\.rb|test/support/[a-z0-9_]+\.(rb|ru)",
    r"observability/[a-z-]+\.yaml", r"observability/alerts/[a-z-]+\.rules(\.test)?\.yml", r"observability/image\.lock", r"observability/RUNBOOK\.md", r"(docs|registries|verification|regressions|benchmarks|\.prod|ci|scripts)/.+\.(md|yaml|yml|json|txt|csv|sh|py)")]
files_all, in_git = universe()
for rel in files_all:
    if rel.startswith("test/support/") and rel not in INFRA:
        fail("pinned-infra", "%s: test/support holds only pinned infrastructure (it is exempt from the test allowlist, so an unpinned file there is an unchecked test)" % rel)
if len(files_all) < 40: fail("closed-world", "only %d files found (an empty walk proves nothing)" % len(files_all))
seen = {}
for rel in files_all:
    why = None
    full = os.path.join(root, rel)
    parts = rel.split("/")
    try:
        if any(os.path.islink(os.path.join(root, *parts[:i + 1])) for i in range(len(parts))): why = "is, or sits under, a symbolic link"
        else:
            st = os.lstat(full)
            if not stat.S_ISREG(st.st_mode): why = "is not a regular file"
    except OSError:
        continue   # listed by git but deleted in the work tree
    if why is None and not any(c.fullmatch(rel) for c in CLASSES): why = "is in no allowed file class (a file the build or a gate could read that the check does not know)"
    if why is None:
        data = open(full, "rb").read()
        if b"\0" in data: why = "holds a NUL byte (binary)"
        else:
            try: data.decode("utf-8")
            except UnicodeDecodeError: why = "is not valid UTF-8"
    if why: seen.setdefault(why, []).append(rel)
for why, rels in seen.items():
    fail("closed-world", "%s %s%s" % (", ".join(rels[:4]), why, " (and %d more)" % (len(rels) - 4) if len(rels) > 4 else ""))

# ---- sig-stubs: signatures must not rewrite the language's own classes or widen to untyped without the ratchet noticing
SIG_TOP = {"Svc", "Rack", "OpenTelemetry"}
UNTYPED_MAX = {"sig/svc.rbs": 31, "sig/stubs/third_party.rbs": 7}
for rel in [x for x in files_all if re.fullmatch(r"sig/.+\.rbs", x)]:
    src = read(rel) or ""
    for i, ln in enumerate(src.split("\n"), 1):
        if not ln or ln[0] in " \t#" or ln == "end": continue
        mt = re.fullmatch(r"(module|class) ([A-Z][A-Za-z0-9_]*)(::[A-Z][A-Za-z0-9_:]*)?( < [A-Za-z0-9_:]+)?", ln)
        if not mt or mt.group(2) not in SIG_TOP: fail("sig-stubs", "%s:%d top-level declaration %r (only module/class under %s)" % (rel, i, ln[:40], sorted(SIG_TOP)))
    n = len(re.findall(r"\buntyped\b", src))
    if n > UNTYPED_MAX.get(rel, 0): fail("sig-stubs", "%s has %d `untyped` (ratchet %d): type it, or move the pin deliberately" % (rel, n, UNTYPED_MAX.get(rel, 0)))

# ---- ruby-version
rv = (read(".ruby-version") or "").strip()
gf = read("Gemfile") or ""
lock = read("Gemfile.lock") or ""
il = read("image.lock") or ""
if not re.fullmatch(r"\d+\.\d+\.\d+", rv): fail("ruby-version", ".ruby-version is not X.Y.Z")
m = re.findall(r"^ruby '(\d+\.\d+\.\d+)'$", gf, re.M)
if m != [rv]: fail("ruby-version", "Gemfile ruby %s != .ruby-version %s" % (m, rv))
m = re.findall(r"^RUBY VERSION\n {2,3}ruby (\S+)$", lock, re.M)
if m != [rv]: fail("ruby-version", "Gemfile.lock RUBY VERSION %s != .ruby-version %s" % (m, rv))
mm = ".".join(rv.split(".")[:2])
images = {}
for ln in il.splitlines():
    if not ln.strip() or ln.startswith("#"): continue
    k, _, v = ln.partition("=")
    images.setdefault(k, []).append(v)
# ---- image-digest
if sorted(images) != ["BUNDLER_VERSION", "RUBY_BUILD_IMAGE", "RUBY_IMAGE"]: fail("image-digest", "image.lock keys are %s (want BUNDLER_VERSION, RUBY_BUILD_IMAGE and RUBY_IMAGE)" % sorted(images))
for k, vs in images.items():
    if len(vs) != 1: fail("image-digest", "%s appears %d times" % (k, len(vs))); continue
    if k == "BUNDLER_VERSION":
        if not re.fullmatch(r"\d+\.\d+\.\d+", vs[0]): fail("image-digest", "BUNDLER_VERSION is not X.Y.Z")
        continue
    mt = re.fullmatch(r"ruby:(\d+\.\d+)(?:\.\d+)?-([a-z0-9-]+)@sha256:[0-9a-f]{64}", vs[0])
    if not mt: fail("image-digest", "%s is not ruby:<tag>@sha256:<64 hex>" % k); continue
    if mt.group(1) != mm: fail("ruby-version", "%s tag is Ruby %s, .ruby-version is %s" % (k, mt.group(1), mm))
    if k == "RUBY_IMAGE" and "slim" not in mt.group(2): fail("image-digest", "RUBY_IMAGE must be a slim variant")

# ---- gemfile-grammar / gemfile-deps
pins = {}
group_depth = 0
for i, ln in enumerate(gf.splitlines(), 1):
    s = ln.strip()
    if not s or s.startswith("#"): continue
    if i <= 2 and False: pass
    if s == "source 'https://rubygems.org'" or re.fullmatch(r"ruby '\d+\.\d+\.\d+'", s): continue
    if re.fullmatch(r"group :(development|test)(, :(development|test))? do", s): group_depth += 1; continue
    if s == "end" and group_depth: group_depth -= 1; continue
    g = re.fullmatch(r"gem '([a-z0-9][a-z0-9_-]*)', '(\d+\.\d+\.\d+(?:\.\d+)?)'", s)
    if g:
        if g.group(1) in pins: fail("gemfile-grammar", "line %d: duplicate gem %s" % (i, g.group(1)))
        pins[g.group(1)] = g.group(2); continue
    fail("gemfile-grammar", "line %d is outside the Gemfile allowlist (exact pins, rubygems.org only): %s" % (i, s[:60]))
if group_depth: fail("gemfile-grammar", "unbalanced group/end")
if not gf.startswith("# frozen_string_literal: true\n"): fail("magic-comment", "Gemfile lacks the magic comment")
NEED = {"rack", "puma", "opentelemetry-sdk", "opentelemetry-exporter-otlp", "minitest", "prop_check", "simplecov", "steep", "rubocop",
        "rubocop-minitest", "rubocop-performance", "bundler-audit"}
BAN = {"rails", "railties", "actionpack", "activesupport", "activerecord", "sinatra", "sorbet", "sorbet-runtime", "pry", "byebug", "debug",
       "mutant", "mutant-rspec", "mutant-minitest", "rspec", "rspec-core", "bootsnap", "webrick"}
for n in sorted(NEED - set(pins)): fail("gemfile-deps", "required gem %s is missing" % n)
for n in sorted(BAN & set(pins)): fail("gemfile-deps", "forbidden gem %s (see PRACTICES.md)" % n)

# ---- lock
secs, cur = {}, None
for ln in lock.splitlines():
    if ln and not ln.startswith(" "): cur = ln; secs.setdefault(cur, []); continue
    if cur is not None: secs[cur].append(ln)
for bad in [s for s in secs if s in ("GIT", "PATH", "PLUGIN SOURCE")]: fail("lock-sources", "the lock has a %s section" % bad)
unknown = [s for s in secs if s not in ("GEM", "PLATFORMS", "DEPENDENCIES", "CHECKSUMS", "RUBY VERSION", "BUNDLED WITH")]
for s in unknown: fail("lock-sources", "unexpected lock section %s" % s)
gem = secs.get("GEM", [])
remotes = [l.strip() for l in gem if l.strip().startswith("remote:")]
if remotes != ["remote: https://rubygems.org/"]: fail("lock-sources", "GEM remotes are %s (want only https://rubygems.org/)" % remotes)
specs = {}
for l in gem:
    mt = re.fullmatch(r"    ([A-Za-z0-9_.-]+) \((\d[^)]*)\)", l)
    if mt: specs[(mt.group(1), mt.group(2))] = 1
plat = sorted(l.strip() for l in secs.get("PLATFORMS", []) if l.strip())
if plat != ["aarch64-linux-gnu", "x86_64-linux-gnu"]: fail("lock-platforms", "PLATFORMS is %s" % plat)
if "CHECKSUMS" not in secs: fail("lock-checksums", "the lock has no CHECKSUMS section (Bundler 4 writes it; regenerate with bundle lock)")
else:
    sums = {}
    nsums = 0
    for l in secs["CHECKSUMS"]:
        mt = re.fullmatch(r"  ([A-Za-z0-9_.-]+) \((\d[^)]*)\) sha256=([0-9a-f]{64})", l)
        if mt: sums[(mt.group(1), mt.group(2))] = 1; nsums += 1
        elif l.strip(): fail("lock-checksums", "malformed checksum line: %s" % l.strip()[:50])
    if set(sums) != set(specs): fail("lock-checksums", "CHECKSUMS and GEM specs differ: %s" % sorted(set(sums) ^ set(specs))[:3])
if len(specs) < 40: fail("lock-sources", "only %d locked specs found (an unparsed lock proves nothing)" % len(specs))
locked = {}
for (n, v) in specs:
    if "-" in v and re.search(r"-(aarch64|x86_64)-linux", v): continue
    locked[n] = v
deps = [l.strip() for l in secs.get("DEPENDENCIES", []) if l.strip()]
depnames = set()
for l in deps:
    mt = re.fullmatch(r"([A-Za-z0-9_.-]+)(?: \(= ([0-9.]+)\))?", l)
    if not mt: fail("lock-match", "DEPENDENCIES entry %r is not an exact pin" % l); continue
    depnames.add(mt.group(1))
    if mt.group(1) not in pins: fail("lock-match", "locked dependency %s is not in the Gemfile" % mt.group(1))
    if not mt.group(2): fail("lock-match", "dependency %s is not pinned with = in the lock" % mt.group(1))
for n, v in pins.items():
    if n not in depnames: fail("lock-match", "Gemfile gem %s is not a lock dependency" % n)
    if locked.get(n) != v: fail("lock-match", "Gemfile pins %s %s, the lock has %s" % (n, v, locked.get(n)))
bw = [l.strip() for l in secs.get("BUNDLED WITH", []) if l.strip()]
pinned_bundler = (images.get("BUNDLER_VERSION") or [None])[0]
if "BUNDLED WITH" not in secs: fail("lock-sources", "no BUNDLED WITH")
elif bw != [pinned_bundler]: fail("lock-bundler", "BUNDLED WITH is %s, the pinned image's Bundler is %s (a different version makes Bundler switch to it and skip CHECKSUMS)" % (bw, pinned_bundler))
if "CHECKSUMS" in secs and nsums != len(specs): fail("lock-checksums", "%d checksum lines for %d locked gem+platform specs" % (nsums, len(specs)))

# ---- bundle-config
cfg = {}
bc = read(".bundle/config") or ""
for ln in bc.splitlines():
    if ln == "---" or not ln.strip(): continue
    mt = re.fullmatch(r'(BUNDLE_[A-Z_]+): "?([^"]*)"?', ln)
    if not mt: fail("bundle-config", "unparseable line %r" % ln); continue
    if mt.group(1) in cfg: fail("bundle-config", "duplicate key %s (Bundler takes the last)" % mt.group(1))
    cfg[mt.group(1)] = mt.group(2)
ALLOWED = {"BUNDLE_FROZEN": {"true"}, "BUNDLE_DISABLE_VERSION_CHECK": {"true"},
           "BUNDLE_SILENCE_ROOT_WARNING": {"true"}, "BUNDLE_JOBS": {"1", "2", "4"}}
for k, v in cfg.items():
    if k not in ALLOWED: fail("bundle-config", "key %s is outside the allowlist" % k)
    elif v not in ALLOWED[k]: fail("bundle-config", "%s=%s is not an allowed value" % (k, v))
if cfg.get("BUNDLE_FROZEN") != "true": fail("bundle-config", "BUNDLE_FROZEN is not true (installs would re-resolve)")

# ---- magic-comment over the tree
SKIP = {"vendor", "coverage", ".steep", ".advisory-db", ".git", "node_modules"}
n_ruby = 0
for dp, dn, fn in os.walk(root):
    dn[:] = [x for x in dn if not (dp == root and x in SKIP)]
    for f in fn:
        if f.endswith(".rb") or f in ("config.ru", "Gemfile", "Steepfile", "Rakefile"):
            n_ruby += 1
            rel = os.path.relpath(os.path.join(dp, f), root)
            try: lines = open(os.path.join(dp, f), encoding="utf-8").read().splitlines()
            except (OSError, UnicodeDecodeError): fail("magic-comment", "%s unreadable" % rel); continue
            body = lines[1:] if lines and lines[0].startswith("#!") else lines
            if not body or body[0] != "# frozen_string_literal: true": fail("magic-comment", "%s does not start with # frozen_string_literal: true" % rel)
if n_ruby < 20: fail("magic-comment", "only %d Ruby files found (an empty walk proves nothing)" % n_ruby)

# ---- dockerfile
df = read("Dockerfile") or ""
instr = []
cont = ""
for ln in df.splitlines():
    if ln.strip().startswith("#") and not cont: continue
    cont += ln.rstrip("\\").strip() + " " if ln.rstrip().endswith("\\") else ln.strip() + " "
    if not ln.rstrip().endswith("\\"): instr.append(cont.strip()); cont = ""
instr = [i for i in instr if i]
args = {i.split()[1] for i in instr if i.startswith("ARG ")}
froms = [i for i in instr if i.upper().startswith("FROM ")]
if len(froms) < 2: fail("dockerfile", "expected a build stage and a runtime stage, found %d FROM" % len(froms))
for f in froms:
    ref = f.split()[1]
    if re.fullmatch(r"\$\{(RUBY_BUILD_IMAGE|RUBY_IMAGE)\}", ref) and ref[2:-1] in args: continue
    if re.fullmatch(r"[a-z0-9./_:-]+@sha256:[0-9a-f]{64}", ref): continue
    fail("dockerfile", "FROM %s is neither an image.lock ARG nor digest-pinned" % ref)
if froms and froms[-1].split()[1] != "${RUBY_IMAGE}": fail("dockerfile", "the runtime stage must be FROM ${RUBY_IMAGE} (slim)")
last = instr[[i for i, x in enumerate(instr) if x.upper().startswith("FROM ")][-1]:] if froms else instr
users = [x.split(None, 1)[1] for x in last if x.upper().startswith("USER ")]
if not users or not re.fullmatch(r"[1-9][0-9]*(:[1-9][0-9]*)?", users[-1]): fail("dockerfile", "the final USER is %s (want a non-root numeric uid)" % (users[-1] if users else "unset"))
envs = " ".join(x for x in instr if x.upper().startswith("ENV "))
def env_val(name):
    vals = re.findall(r"(?:^|\s)%s=(\S+)" % name, envs)
    return vals[-1] if vals else None
if env_val("BUNDLE_FROZEN") != "true": fail("dockerfile", "ENV BUNDLE_FROZEN is not true")
if env_val("BUNDLE_WITHOUT") != "development:test": fail("dockerfile", "ENV BUNDLE_WITHOUT is not development:test")
for x in instr:
    if x.upper().startswith("ADD "): fail("dockerfile", "ADD is refused (use COPY)")
    if re.match(r"COPY (--\S+ )*\.\s+\S+$", x): fail("dockerfile", "COPY . is refused (copy named paths)")
    if x.startswith("RUN ") and "bundle install" in x and re.search(r"--no-frozen|BUNDLE_FROZEN=(false|0)|bundle config (set )?(--local )?frozen (false|0)", x):
        fail("dockerfile", "bundle install without frozen mode")
if not any(x.upper().startswith("HEALTHCHECK ") for x in last): fail("dockerfile", "no HEALTHCHECK in the runtime stage")
cmds = [x for x in last if x.upper().startswith("CMD ")]
if len(cmds) != 1 or "puma" not in cmds[0]: fail("dockerfile", "the runtime stage must have exactly one CMD running puma")

# ---- make-targets
mk = (read("Makefile") or "") + "\n" + (read("unit.mk") or "")
tg = {}
cur = None
for ln in mk.splitlines():
    mt = re.match(r"([A-Za-z0-9_-]+):(?!=)", ln)
    if mt and not ln.startswith("\t"): cur = mt.group(1); tg.setdefault(cur, []); continue
    if ln.startswith("\t") and cur: tg[cur].append(ln[1:])
    elif ln.strip() and not ln.startswith("#"): cur = cur if ln.startswith(" ") else None
for t in ("check-fast", "verify", "test", "lint", "typecheck", "boundary", "lock-check", "test-lanes-cover", "audit", "preflight"):
    if t not in tg: fail("make-targets", "target %s is not defined" % t)
    elif t != "verify" and not [r for r in tg[t] if r.strip() and not r.strip().startswith("@echo")]: fail("make-targets", "target %s has no real recipe" % t)
for t, recipe in tg.items():
    for r in recipe:
        if r.lstrip("@").startswith("-") or re.search(r"\|\|\s*true\s*$", r): fail("make-targets", "target %s swallows failure: %s" % (t, r[:50]))
body = "\n".join(r for r in tg.get("check-fast", []) if not r.lstrip("@").startswith("echo"))
for part, why in (("rubocop", "lint"), ("steep check", "type check"), ("boundary.rb", "zone gate"), ("INSTALL", "frozen install"), ("TESTS", "test run")):
    if part not in body: fail("make-targets", "check-fast does not run the %s (%s)" % (part, why))
if "preflight" not in re.findall(r"^check-fast:(.*)$", mk, re.M)[0:1].__str__(): fail("make-targets", "check-fast does not depend on preflight")
vline = re.findall(r"^verify:(.*)$", mk, re.M)
if not vline or not all(x in vline[0] for x in ("check-fast", "lock-check", "test-lanes-cover")): fail("make-targets", "verify must depend on check-fast, lock-check, test-lanes-cover")
if "bundle install" not in mk or "--jobs" not in mk: fail("make-targets", "INSTALL is not a bundle install")
if re.search(r"bundle (install|update|lock)[^\n]*--(no-frozen|redownload)|BUNDLE_FROZEN=(false|0)|bundle config[^\n]*frozen (false|0)", mk): fail("make-targets", "an install step leaves frozen mode")

# ---- zones
zd = {}
for z in ("core", "orchestration", "shell"):
    p = os.path.join(root, "lib", "svc", z)
    zd[z] = [f for f in os.listdir(p) if f.endswith(".rb")] if os.path.isdir(p) else []
    if not zd[z]: fail("zones", "lib/svc/%s has no Ruby file" % z)
bd = read("gates/boundary.rb") or ""
for rule in ("Ripper.sexp", "Ripper.lex", "ZONE_NAME", "ALLOWED_CONSTS", "DENIED_CALLS", "KERNEL_OK", "zone-define", "zone-require", "zone-const", "zone-reopen", "dynamic-dispatch", "core-purity", "test-exit-green", "suppression", "realpath"):
    if rule not in bd: fail("zones", "gates/boundary.rb no longer implements %s" % rule)
ta = read("gates/test_allowlist.rb") or ""
for rule in ("test-allowlist", "REFUSED", "CONSTS", "def test_requires"):
    if rule not in ta: fail("zones", "gates/test_allowlist.rb no longer implements %s (the test-source allowlist)" % rule)
if not os.path.isfile(os.path.join(root, "test/architecture/test_boundaries.rb")): fail("zones", "test/architecture/test_boundaries.rb is missing (the runtime proof that core loads alone)")

# ---- lint-config
rc = read(".rubocop.yml") or ""
for ext in ("rubocop-minitest", "rubocop-performance"):
    if not re.search(r"^  - %s$" % ext, rc, re.M): fail("lint-config", ".rubocop.yml lacks the %s plugin" % ext)
if not re.search(r"^  NewCops: enable$", rc, re.M): fail("lint-config", "NewCops is not enabled")
if not re.search(r"^  TargetRubyVersion: %s$" % re.escape(mm), rc, re.M): fail("lint-config", "TargetRubyVersion is not %s" % mm)
if re.search(r"^\s*Enabled: false$", re.sub(r"Style/Documentation:\n  Enabled: false", "", rc), re.M): fail("lint-config", "a cop is disabled (only Style/Documentation may be)")
sf = read("Steepfile") or ""
if not re.search(r"^  configure_code_diagnostics\(D::Ruby\.strict\)$", sf, re.M): fail("lint-config", "Steepfile is not strict")
if not re.search(r"^  check 'lib'$", sf, re.M): fail("lint-config", "Steepfile does not check lib")

# ---- coverage-floor
th = read("gates/coverage.rb") or ""
fl = read("gates/coverage_floor.rb") or ""
thelper = read("test/test_helper.rb") or ""
if not re.search(r"^require_relative '\.\./gates/coverage'$", thelper, re.M): fail("coverage-floor", "test/test_helper.rb does not load gates/coverage.rb")
if re.search(r"\bSimpleCov\b", thelper): fail("coverage-floor", "test_helper.rb names SimpleCov (the floor lives in the pinned gates/coverage.rb)")
ml, mb = re.search(r"^  LINE = (\d+)$", fl, re.M), re.search(r"^  BRANCH = (\d+)$", fl, re.M)
if not (ml and mb): fail("coverage-floor", "gates/coverage_floor.rb has no `LINE = N` and `BRANCH = M`")
else:
    if int(ml.group(1)) < 90: fail("coverage-floor", "line floor %s is below 90" % ml.group(1))
    if int(mb.group(1)) < 80: fail("coverage-floor", "branch floor %s is below 80" % mb.group(1))
if not re.search(r"^  minimum_coverage line: CoverageFloor::LINE, branch: CoverageFloor::BRANCH$", th, re.M): fail("coverage-floor", "gates/coverage.rb does not enforce the floors from coverage_floor.rb")
if not re.search(r"^\s*enable_coverage :branch\s*$", th, re.M): fail("coverage-floor", "branch coverage is not enabled")

# ---- observability
def entries(rel):
    out, cur = [], None
    for ln in (read(rel) or "").splitlines():
        if ln.startswith("#") or not ln.strip(): continue
        mt = re.match(r"- name: (\S+)$", ln)
        if mt: cur = {"name": mt.group(1)}; out.append(cur); continue
        kv = re.match(r"  (type|labels|emitted_by|attrs): (.*)$", ln)
        if kv and cur is not None: cur[kv.group(1)] = kv.group(2)
    return out
mets, spans = entries("observability/emitted-metrics.yaml"), entries("observability/spans.yaml")
if not mets: fail("observability", "emitted-metrics.yaml has no entries")
if not spans: fail("observability", "spans.yaml has no entries")
for e in mets:
    if not re.fullmatch(r"svc_[a-z][a-z0-9_]*", e["name"]): fail("observability", "metric %s is not svc_snake_case" % e["name"])
    if e.get("type") not in ("counter", "gauge", "histogram"): fail("observability", "metric %s has type %s" % (e["name"], e.get("type")))
    if "labels" not in e: fail("observability", "metric %s has no labels" % e["name"])
for e in spans:
    if not re.fullmatch(r"svc(\.[a-z][a-z0-9_]*)+", e["name"]): fail("observability", "span %s is not svc.dotted" % e["name"])
    if "emitted_by" not in e: fail("observability", "span %s has no emitted_by" % e["name"])

# ---- alert-rules: when a rules file exists, its test, the pinned promtool image and the runbook must exist and agree
def yml_lines(src):
    """(indent, text) of non-blank, non-comment lines"""
    return [(len(x) - len(x.lstrip()), x.strip()) for x in src.splitlines() if x.strip() and not x.lstrip().startswith("#")]
def test_cases(tl):
    """(alertname, fired) per alert_rule_test item, whatever the key order inside the item; fired is None when the item declares no exp_alerts"""
    out, i = [], 0
    while i < len(tl):
        if tl[i][1] != "alert_rule_test:" or i + 1 >= len(tl) or not tl[i + 1][1].startswith("- "):
            i += 1; continue
        ii, k, items = tl[i + 1][0], i + 1, []
        while k < len(tl):
            ind, tx = tl[k]
            if ind < ii or (ind == ii and not tx.startswith("- ")): break
            if ind == ii: items.append([])
            items[-1].append(k)
            k += 1
        for it in items:
            name, fired = None, None
            for k2 in it:
                ind, tx = tl[k2]
                if k2 == it[0]: tx, ind = tx[2:], ii + 2
                if ind != ii + 2: continue
                m = re.fullmatch(r"alertname: (\S+)", tx)
                if m: name = m.group(1)
                if tx.startswith("exp_alerts:"):
                    rest = re.sub(r"(^|\s)#.*", "", tx[len("exp_alerts:"):]).strip()  # an inline comment is cut at the first " #" (also inside a quoted flow-list string: that can only leave a still-"[" value, never turn a list into "[ ]")
                    nxt = tl[k2 + 1] if k2 + 1 < len(tl) else (0, "")
                    if re.fullmatch(r"\[\s*\]", rest): fired = False
                    elif rest.startswith("[") or (rest == "" and nxt[1].startswith("- ") and nxt[0] >= ii + 2): fired = True
                    else: fired = None  # bare, null or ~: promtool reads them as "no alerts" but the module wants a stated quiet case
            if name is not None: out.append((name, fired))
        i = k
    return out
rules_files = [x for x in files_all if re.fullmatch(r"observability/alerts/[a-z-]+\.rules\.yml", x)]
tests_files = [x for x in files_all if re.fullmatch(r"observability/alerts/[a-z-]+\.rules\.test\.yml", x)]
for tf in tests_files:
    if tf.replace(".rules.test.yml", ".rules.yml") not in rules_files: fail("alert-rules", "%s has no sibling rules file" % tf)
if rules_files:
    lock = {}
    for ln in (read("observability/image.lock") or "").splitlines():
        mt = re.fullmatch(r"\s*(prometheus\.(?:image|tag|digest))\s*=\s*(\S+)\s*", ln)
        if mt: lock.setdefault(mt.group(1), []).append(mt.group(2))
    for k in ("prometheus.image", "prometheus.tag", "prometheus.digest"):
        if len(lock.get(k, [])) != 1: fail("alert-rules", "observability/image.lock needs exactly one %s line" % k)
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", (lock.get("prometheus.digest") or [""])[0]): fail("alert-rules", "observability/image.lock prometheus.digest is not sha256: + 64 hex")
    if "latest" in lock.get("prometheus.tag", []): fail("alert-rules", "observability/image.lock prometheus.tag must not be latest")
    runbook = read("observability/RUNBOOK.md")
    if runbook is None: fail("alert-rules", "observability/RUNBOOK.md is missing")
    anchors, fence = set(), None  # fence: (char, length) of the open CommonMark fence
    for ln in (runbook or "").splitlines():
        if fence is not None:
            fm = re.fullmatch(r" {0,3}(`{3,}|~{3,})[ \t]*", ln)
            if fm and fm.group(1)[0] == fence[0] and len(fm.group(1)) >= fence[1]: fence = None
            continue
        fm = re.match(r" {0,3}(`{3,}|~{3,})(.*)", ln)
        if fm and not (fm.group(1)[0] == "`" and "`" in fm.group(2)): fence = (fm.group(1)[0], len(fm.group(1))); continue
        mt = re.fullmatch(r"## (.+?)\s*", ln)
        if mt: anchors.add(re.sub(r" ", "-", re.sub(r"[^a-z0-9 -]", "", mt.group(1).lower())))
    for rf in rules_files:
        tf, base = rf.replace(".rules.yml", ".rules.test.yml"), os.path.basename(rf)
        tsrc = read(tf)
        fired, quiet, undecl = set(), set(), []
        if tsrc is None: fail("alert-rules", "%s has no sibling %s" % (rf, os.path.basename(tf)))
        else:
            tl = yml_lines(tsrc)
            entries_rf, inlist = [], False
            for ind, tx in tl:
                if ind == 0 and tx == "rule_files:": inlist = True; continue
                if inlist and ind == 0 and not tx.startswith("- "): inlist = False
                if inlist and tx.startswith("- "): entries_rf.append(tx[2:].strip().strip("\"'"))
            if entries_rf != [base]: fail("alert-rules", "%s rule_files must list exactly %s (found %s)" % (tf, base, entries_rf))
            for nm, fi in test_cases(tl):
                if fi is None:
                    if nm not in undecl: undecl.append(nm)
                elif fi: fired.add(nm)
                else: quiet.add(nm)
            for nm in undecl: fail("alert-rules", "%s: the alert_rule_test for %s has no exp_alerts: add `exp_alerts: []` (a quiet case) or `exp_alerts:` with the list of expected alerts (a firing case)" % (os.path.basename(tf), nm))
        cur, ann, scal, seen = None, None, None, {}
        for ind, tx in yml_lines(read(rf) or ""):
            if scal is not None:
                if ind > scal: continue
                scal = None
            mt = re.fullmatch(r"- alert: (\S+)", tx)
            if mt: cur = mt.group(1); seen[cur] = None; ann = None; continue
            if ann is not None and ind <= ann: ann = None
            if tx == "annotations:": ann = ind; continue
            if re.fullmatch(r"[A-Za-z_]+: [|>][-+]?", tx): scal = ind; continue
            mt = re.fullmatch(r'runbook: "(\S+)"', tx)
            if mt and cur is not None and ann is not None: seen[cur] = mt.group(1)
        if not seen: fail("alert-rules", "%s holds no alert" % rf)
        for name, rb in seen.items():
            if rb is None or not rb.startswith("RUNBOOK.md#"): fail("alert-rules", "alert %s has no runbook annotation of the form RUNBOOK.md#anchor" % name)
            elif rb[len("RUNBOOK.md#"):] not in anchors: fail("alert-rules", "alert %s runbook anchor %s has no matching ## heading in RUNBOOK.md" % (name, rb))
            elif name.lower() not in anchors: fail("alert-rules", "alert %s has no ## %s heading in RUNBOOK.md" % (name, name))
            if tsrc is not None and name not in undecl and name not in fired: fail("alert-rules", "alert %s has no firing case (a test with non-empty exp_alerts) in %s" % (name, os.path.basename(tf)))
            if tsrc is not None and name not in undecl and name not in quiet: fail("alert-rules", "alert %s has no quiet case (a test with empty exp_alerts) in %s" % (name, os.path.basename(tf)))

# ---- config-docs
cfgsrc = read("lib/svc/shell/config.rb") or ""
names = set(re.findall(r"'((?:SVC|OTEL)_[A-Z_]+)'", cfgsrc))
readme = read("README.md") or ""
if len(names) < 8: fail("config-docs", "config.rb reads only %d variables (an unparsed file proves nothing)" % len(names))
for n in sorted(names):
    if n not in readme: fail("config-docs", "%s is read by config.rb but not documented in README.md" % n)
for n in sorted(set(re.findall(r"`((?:SVC)_[A-Z_]+)`", readme)) - names): fail("config-docs", "README documents %s, which config.rb does not read" % n)

# ---- secrets
for dp, dn, fn in os.walk(root):
    dn[:] = [x for x in dn if not (dp == root and x in SKIP)]
    for f in fn:
        try: txt = open(os.path.join(dp, f), encoding="utf-8").read()
        except (OSError, UnicodeDecodeError): continue
        if re.search(r"-----BEGIN [A-Z ]*PRIVATE KEY-----", txt) or re.search(r"\b(AKIA[0-9A-Z]{16}|ghp_[A-Za-z0-9]{36}|xox[bp]-[0-9A-Za-z-]{20,})\b", txt):
            fail("secrets", "secret-looking material in %s" % os.path.relpath(os.path.join(dp, f), root))

# ---- module-json (only with --manifest)
if manifest:
    if not modjson: fail("module-json", "--manifest given but no module.json next to scripts/")
    else:
        def nodupes(pairs):
            ks = [k for k, _ in pairs]
            if len(ks) != len(set(ks)): raise ValueError("duplicate key")
            return dict(pairs)
        try:
            m = json.load(open(modjson, encoding="utf-8"), object_pairs_hook=nodupes)
            if m.get("id") != "service-ruby": fail("module-json", "id is not service-ruby")
            if m.get("source") != "template": fail("module-json", "source is not template")
            if m.get("unit", {}).get("language") != "ruby" or m.get("unit", {}).get("kind") != "service": fail("module-json", "unit is not service/ruby")
            for g, t in m.get("placement", {}).items():
                if t not in ("root", "unit"): fail("module-json", "placement %s -> %s" % (g, t))
            for e in sorted(os.listdir(root)):
                if e in ("vendor", "coverage", ".steep", ".advisory-db"): continue
                if not any(re.fullmatch(re.escape(g).replace("\\*\\*", ".*").replace("\\*", "[^/]*"), e) or g.startswith(e + "/") for g in m["placement"]):
                    fail("module-json", "top-level %s is not covered by any placement glob (the assembler would drop it)" % e)
        except (ValueError, OSError) as ex: fail("module-json", "module.json unreadable: %s" % ex)


# ---- build-files: the build-relevant file set is DISCOVERED and must equal the pinned list
BUILD_PAT = re.compile(r"(^|/)(Gemfile(\.lock)?|[^/]*\.gemspec|Rakefile|\.rubocop[^/]*\.yml|\.rubocop_todo\.yml|Steepfile|\.bundle/config|\.bundle|Dockerfile[^/]*|Makefile|[^/]*\.mk|\.ruby-version|\.tool-versions|image\.lock|config\.ru|puma\.rb|\.standard\.yml|\.simplecov|\.rspec|\.mutant\.yml|mutant\.yml|\.github/workflows/[^/]*|\.gitattributes|\.envrc|\.env[^/]*)$")
PINNED = {"Gemfile", "Gemfile.lock", "Steepfile", ".bundle/config", "Dockerfile", "Makefile", "unit.mk", ".ruby-version", "image.lock", "config.ru",
          "config/puma.rb", ".rubocop.yml"}
found = set()
for dp, dn, fn in os.walk(root):
    dn[:] = [x for x in dn if not (dp == root and x in SKIP)]
    for f in fn:
        rel = os.path.relpath(os.path.join(dp, f), root)
        if BUILD_PAT.search(rel) and not rel.startswith("scripts/") and rel != "observability/image.lock": found.add(rel)   # the promtool pin: alert-rules reads it, no build does
workflows = sorted(x for x in found if x.startswith(".github/workflows/"))
for x in sorted(found - PINNED - {WORKFLOW}): fail("build-files", "unexpected build-relevant file %s (nested config / extra build file)" % x)
for x in sorted(PINNED - found): fail("build-files", "pinned build file %s is missing" % x)

# ---- argv allowlist for Makefile / unit.mk recipes and Dockerfile RUN lines
SEG_OK = [r"(IN_RUBY_ADVISORY=\$\(IN_RUBY_ADVISORY\) )?\$\(IN\) (sh -c '\$\(INSTALL\)( && .+)?'|ruby gates/boundary\.rb \.)", r"bash \$\(UNIT_DIR\)(gates/unit-check|gates/live)\.sh( \$\(UNIT_DIR\))?",
          r"echo \"[a-z-]+: ok[^\"]*\"", r"grep -q 'BUNDLE_FROZEN=true' \$\(UNIT_DIR\)Dockerfile", r"stray=\"\$\$\(find .*", r"if \[ -n \"\$\$stray\" \].*"]
INNER_OK = [r"\$\(INSTALL\)", r"\$\(TESTS\)", r"bundle exec rubocop", r"bundle exec steep check", r"ruby gates/boundary\.rb \.", r"bundle check",
            r"bundle exec bundle-audit check --no-update --database \"\$\$ADVISORY_DB\"", r"bundle exec bundle-audit update \"\$\$ADVISORY_DB\""]
VARS = {"INSTALL": r"bundle check >/dev/null 2>&1 \|\| bundle install --jobs 2 --quiet", "TESTS": r"bundle exec ruby -Ilib -Itest gates/run_tests\.rb"}
for name, rx in VARS.items():
    ms = re.findall(r"^%s := (.*)$" % name, mk, re.M)
    if len(ms) != 1 or not re.fullmatch(rx, ms[0]): fail("build-argv", "%s is not the pinned command (%s)" % (name, (ms or ['unset'])[0][:60]))
for t, recipe in tg.items():
    for r in recipe:
        line = r.strip().lstrip("@")
        if re.search(r"\|\|", line, re.I) and not line.startswith("stray=") : fail("build-argv", "target %s: `||` in recipe: %s" % (t, line[:50]))
        if re.search(r";\s*(true|:)\s*$|continue-on-error", line, re.I): fail("build-argv", "target %s: swallowed failure: %s" % (t, line[:50]))
        if line.startswith("stray=") or line.startswith("if [ -n") or line.startswith("fi") or not line: continue
        if not any(re.fullmatch(x, line) for x in SEG_OK): fail("build-argv", "target %s: command outside the allowlist: %s" % (t, line[:70])); continue
        m2 = re.fullmatch(r"\$\(IN\) sh -c '(.*)'", line)
        if m2:
            for seg in re.split(r" && ", m2.group(1)):
                if not any(re.fullmatch(x, seg.strip()) for x in INNER_OK): fail("build-argv", "target %s: inner command outside the allowlist: %s" % (t, seg[:60]))
for x in instr:
    if x.startswith("RUN "):
        for seg in re.split(r" && | ; ", x[4:]):
            seg = seg.strip().rstrip("\\").strip()
            if not (re.fullmatch(r"bundle install --jobs 2 --quiet", seg) or re.fullmatch(r"rm -rf vendor/bundle/ruby/\*/(cache|gems/\*/(test|spec))( vendor/bundle/ruby/\*/gems/\*/(test|spec))*", seg)
                    or re.fullmatch(r"groupadd --system --gid 10001 app", seg) or re.fullmatch(r"useradd --system --uid 10001 --gid 10001 --no-create-home --shell /usr/sbin/nologin app", seg)):
                fail("build-argv", "Dockerfile RUN segment outside the allowlist: %s" % seg[:60])
for sh in ("gates/in-ruby.sh", "gates/live.sh", "gates/image-lock.sh"):
    txt = read(sh) or ""
    for ln in txt.splitlines():
        if re.search(r"\|\|\s*(true|:)\s*$", ln.strip()) and "cleanup" not in ln and "docker rm" not in ln and "docker rmi" not in ln and "2>/dev/null" not in ln: fail("build-argv", "%s swallows a failure: %s" % (sh, ln.strip()[:50]))

# ---- container-cleanup: every wrapper that runs `docker run` removes only the container IT created -------------------------------------
# A timeout or a signal above the wrapper kills only the docker CLIENT; the container would live on. The wrapper removes it by ID from
# --cidfile (never by name: a name can belong to someone else's container), from a private `mktemp -d` that no -v mounts (code in a
# container could otherwise write another container's id there), after validating the id as 64 lowercase hex, on EXIT, INT and TERM.
# The container CLI as a command word: docker, podman, or a variable-held binary ("$DOCKER", ${DOCKER_BIN}); `run` may follow `container`, and a line
# continuation between the words is joined before matching.
_DK = r"""(?:\bdocker(?:-compose)?|\bpodman|\bnerdctl|"?\$\{?DOCKER\w*\}?"?)"""
_RUN = _DK + r"\s+(?:(?:container|compose)\s+)?(?:run|create)\b"

def cleanup_problems(txt):
    code = [l for l in txt.splitlines() if not l.lstrip().startswith("#")]
    body = re.sub(r"\\\n[ \t]*", " ", "\n".join(code))
    runs = len(re.findall(_RUN + r"|\(run ", body))
    if runs == 0:
        return []
    bad = []
    if any("compose" in x.group(0) for x in re.finditer(_RUN, body)):
        bad.append("a `docker compose run` can never comply: it has no way to record its container id, so nothing could remove it by id; use `docker run --cidfile`")
    if len(re.findall(r"--cidfile\b", body)) < runs:
        bad.append("a `docker run` has no --cidfile (%d runs, %d --cidfile)" % (runs, len(re.findall(r"--cidfile\b", body))))
    mounts = set(re.findall(r"-v\s+\"?\$\{?(\w+)", body))
    for v in re.findall(r"--cidfile\s+\"?\$\{?(\w+)", body):
        if v in mounts or v != "cidd":
            bad.append("--cidfile under $%s, not the private $cidd (a mounted directory would let a container write another container's id)" % v)
    if not re.search(r"""^\s*cidd="\$\(mktemp -d\s""", body, re.M):
        bad.append("$cidd is not a private `mktemp -d`")
    for m in re.finditer(_DK + r"\s+(?:container\s+)?rm\b([^\n;&|)>]*)", body):
        if m.group(1).strip() != '-f "$id"':
            bad.append("`docker rm%s`: only `docker rm -f \"$id\"` (the validated cidfile id) is allowed" % m.group(1).rstrip())
    if re.search(_DK + r"\s+(?:container\s+)?(rm|kill|stop)\b[^\n]*(--name|\$name|\$\{name)", body):
        bad.append("a container is removed or stopped by name")
    if re.search(_DK + r"\s+(?:container\s+)?rm\b", body) and not re.search(r"\$id\s*=~\s*\^\[0-9a-f\]\{64\}\$", body):
        bad.append("the cidfile id is not validated as 64 lowercase hex before `docker rm`")
    for m in re.finditer(_DK + r"\s+(?:image\s+rm|rmi)\b([^\n;&|)>]*)", body):
        if m.group(1).strip() != '"$img"':
            bad.append("`docker rmi%s`: only an image id this run's build wrote (\"$img\", validated) may be removed, never a name or tag" % m.group(1).rstrip())
    if re.search(_DK + r"\s+(?:image\s+rm|rmi)\b", body) and not re.search(r"\$img\s*=~\s*\^sha256:\[0-9a-f\]\{64\}\$", body):
        bad.append("the image id is not validated as sha256:<64 hex> before `docker rmi`")
    if re.search(_DK + r"\s+(?:\w+\s+)*prune\b|" + _DK + r"\s+(?:volume|network)\s+rm\b", body):
        bad.append("a prune or a volume/network removal can remove what this run did not create")
    for m in re.finditer(r"(?<![\w-])rm\s+-\w*r\w*\s+([^\n;&|]*)", body):
        if m.group(1).split("2>")[0].strip() != '"$cidd"':
            bad.append("`rm -rf %s`: only the wrapper's own mktemp path \"$cidd\" may be removed" % m.group(1).strip()[:40])
    if re.search(_DK + r"\s+(?:container\s+)?rm\b|" + _DK + r"\s+(?:image\s+rm|rmi)\b", body):
        for sig in ("EXIT", "INT", "TERM"):
            if not re.search(r"^\s*trap\s+\S.*\s%s\s*$" % sig, body, re.M):
                bad.append("no trap on %s" % sig)
    elif not re.search(r"^\s*trap\s", body, re.M):
        bad.append("no exit trap removes the container")
    return bad

_gd = os.path.join(root, "gates")
for _f in sorted(os.listdir(_gd)) if os.path.isdir(_gd) else []:
    if _f.endswith(".sh") and _f != "unit-check.sh":
        for _why in cleanup_problems(read("gates/" + _f) or ""):
            fail("container-cleanup", "gates/%s: %s" % (_f, _why))

# ---- suppressions: raw text, no lexing. A comment IS text, so a marker in any comment appears in the raw file; the scan is a
# superset (it also flags a marker inside a string), which is fine for the lint, type and coverage switches below.
SUPP = re.compile(r"(rubocop|standard)\s*:\s*(disable|todo)|steep\s*:\s*ignore|:nocov:|nocov_token|sorbet\s*:\s*(ignore|false)|type\s*:\s*ignore|simplecov\s*:\s*ignore|T\.unsafe|#\s*typed\s*:|rbs\s*:\s*skip|SimpleCov\.(skip|add_filter)|add_group", re.I)
for dp, dn, fn in os.walk(root):
    dn[:] = [x for x in dn if not (dp == root and (x in SKIP or x == "gates"))]
    for f in fn:
        if not (f.endswith((".rb", ".ru", ".rbs")) or f in ("Gemfile", "Steepfile")): continue
        rel = os.path.relpath(os.path.join(dp, f), root)
        src = read(rel)
        if src is None: fail("suppression", "%s is unreadable (undecodable or special file)" % rel); continue
        for i, ln in enumerate(src.split("\n"), 1):
            if SUPP.search(ln): fail("suppression", "%s:%d carries a suppression marker: %s" % (rel, i, ln.strip()[:50]))
if re.search(r"^\s*Enabled:\s*false", rc, re.M | re.I) and rc.count("Enabled: false") > 1: fail("suppression", ".rubocop.yml disables more than one cop")

# ---- zone graph from every require_relative literal (second, independent parser next to Ripper)
GRAPH_OK = {"core": {"core"}, "orchestration": {"core", "orchestration"}, "shell": {"core", "orchestration", "shell"}}
for z in GRAPH_OK:
    zp = os.path.join(root, "lib", "svc", z)
    for f in (os.listdir(zp) if os.path.isdir(zp) else []):
        if not f.endswith(".rb"): continue
        raw = read("lib/svc/%s/%s" % (z, f)) or ""
        src = code_lines(raw)
        for mt in re.finditer(r"\b(require_relative|require|load|autoload)\b[ (]*([^\n]*)", src):
            rawline = raw.splitlines()[src.count("\n", 0, mt.start())]
            lit = re.search(r"(?:require_relative|require|load|autoload)\b[ (]*(?::\w+,\s*)?'([^']*)'", rawline)
            if not lit:
                if z != "shell": fail("zone-graph", "%s/%s: %s with a non-literal argument" % (z, f, mt.group(1)))
                continue
            if mt.group(1) == "require_relative":
                tgt = os.path.normpath(os.path.join("lib/svc", z, lit.group(1)))
                parts = tgt.split("/")
                tz = parts[2] if len(parts) > 3 and parts[:2] == ["lib", "svc"] else None
                if tz not in GRAPH_OK[z]: fail("zone-graph", "%s/%s requires %s (zone %s)" % (z, f, tgt, tz))
            elif z != "shell": fail("zone-graph", "%s/%s: %s '%s' (only shell may load libraries)" % (z, f, mt.group(1), lit.group(1)))
        if z != "shell" and re.search(r"\b(const_get|Object\.const|send|public_send|eval|instance_eval|class_eval|ENV|__send__|binding|ObjectSpace)\b", src):
            fail("zone-graph", "%s/%s: reflection or environment access in a pure zone" % (z, f))
env_files = [os.path.relpath(os.path.join(dp, f), root) for dp, dn, fn in os.walk(os.path.join(root, "lib")) for f in fn if f.endswith(".rb") and re.search(r"\bENV\b", code_lines(open(os.path.join(dp, f), encoding="utf-8").read()))]
if env_files != ["lib/svc/shell/config.rb"]: fail("env-one-place", "ENV is read in %s (want exactly lib/svc/shell/config.rb)" % env_files)

# ---- literal FROM must equal image.lock
lockvals = {v[0] for v in images.values() if len(v) == 1}
for f in froms:
    ref = f.split()[1]
    if "@sha256:" in ref and ref not in lockvals: fail("dockerfile", "FROM %s is not an image.lock reference" % ref[:60])
if any(x.upper().startswith("FROM ") and " AS " in x.upper() and x.split()[1] != "${RUBY_BUILD_IMAGE}" for x in instr[:1]): fail("dockerfile", "the build stage must be FROM ${RUBY_BUILD_IMAGE}")
post_user = [x for x in last[last.index(next((y for y in last if y.upper().startswith("USER ")), "")):] if x.upper().startswith("USER ")] if users else []
if len(post_user) > 1: fail("dockerfile", "more than one USER in the runtime stage")

# ---- workflow (only when the unit ships one): YAML-ish parse, minimal permissions, SHA-pinned uses, no swallowed failure
for wf in workflows:
    w = read(wf) or ""
    if not re.search(r"^permissions:\s*\n  contents: read\s*$", w, re.M): fail("workflow", "%s: top-level permissions must be exactly contents: read" % wf)
    if re.search(r"^[ \t]+permissions:", w, re.M): fail("workflow", "%s: job-level permissions widen the token" % wf)
    for u in re.findall(r"uses:\s*(\S+)", w):
        if not re.fullmatch(r"[\w./-]+@[0-9a-f]{40}", u): fail("workflow", "%s: uses %s is not pinned to a 40-hex SHA" % (wf, u))
    if re.search(r"continue-on-error|\|\|\s*(true|:)|secrets\.", w, re.I): fail("workflow", "%s: continue-on-error, swallowed failure or secret reference" % wf)
    if re.search(r"^\s*schedule:|\bcron:", w, re.M): fail("workflow", "%s: the workflow defines a schedule (no scheduled workflows: the audit runs in the verify job on every pull request and push)" % wf)
    paths = set(re.findall(r"^[ \t]+- [\"']?([^\"'\n]+?)[\"']?[ \t]*$", w, re.M))
    for need in ("Gemfile", "Gemfile.lock", "lib/**", "Dockerfile", "image.lock"):
        if need not in paths: fail("workflow", "%s: paths filter lacks %s" % (wf, need))

for f in fails: print(f)
print("service-ruby-check: ok" if not fails else "service-ruby-check: FAIL %d" % len(fails))
sys.exit(1 if fails else 0)
PYEOF
