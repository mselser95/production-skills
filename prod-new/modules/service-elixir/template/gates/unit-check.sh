#!/usr/bin/env bash
# service-elixir-check.sh [--manifest] [--only RULE] [unit-dir]: hermetic static check of the Elixir service
# template (bash + python3, no Elixir, no docker, no network, seconds). Default dir: the module's template/.
# Prints `FAIL <rule>: <why>` per violation and `service-elixir-check: ok|FAIL n`. Every rule PARSES its input
# (mix.exs deps, the lock, Makefile rules, image.lock keys, Elixir sources with comments and strings blanked by a
# lexer, the manifests); an allowlist that does not match fails closed. A rule that crashes reports
# `FAIL <rule>: internal error` (never a traceback, never a silent pass), and `self-count` fails when a rule did not
# reach its end.
#
# WHAT THIS CHECK CANNOT CATCH (state, do not assume):
#   - a malicious dependency that is in mix.exs, locked and checksummed (the outer checksum proves the bytes did not
#     change, not that they are benign) or a vulnerable one nobody listed: security/known-bad-versions.tsv is a floor,
#     `make audit` (osv-scanner, online) is the audit
#   - a PR that edits this script and the files it pins together: that is CODEOWNERS + branch protection on gates/, the
#     workflow and image.lock (a repository setting). In an ASSEMBLED unit gates/unit-check.sh has no module copy to
#     compare with: byte identity with scripts/service-elixir-check.sh is enforced only in the module tree
#   - code that evades the text rules without leaving the language (a dynamic `apply(mod, fun, args)` in the core, a macro
#     that expands to a forbidden call); the compiled-code architecture test (test/architecture) is the real judge of
#     the zones, this check is its early gate and checks that the test and its planted-violation fixtures exist
#   - the Hex archive and rebar3 are installed from the network by `make deps`; they are compared with image.lock after
#     the install, not verified by a signature
#   - `build-outputs` uses git ls-files and is skipped outside a git work tree
#
# RULES
#   files            every required file exists
#   readable         a symlink, a special file or a file that is not UTF-8 FAILS (never skipped)
#   ascii            every text file of the unit is printable ASCII
#   secrets          no private key material in the tree
#   gitignore        _build/, deps/, .mix-home/ and bom.json are ignored
#   build-outputs    no tracked file under _build/, deps/, .mix-home/ and no tracked bom.json (git ls-files; skipped outside git)
#   closed-world     every file is known (pinned name or directory) or refused by name
#   exact-pins       mix.exs: `elixir:` and every dependency requirement is `== x.y.z`, no git/path/github/override
#                    beyond the recorded one, no `in_umbrella`
#   dep-allowlist    every dependency is on the allowlist, with its scope (only: :test / :dev) as recorded
#   lock-reach       mix.lock parses, every entry is hexpm with a 64-hex outer checksum, every declared dependency is
#                    locked at its declared version, every locked package is reachable from the declared ones, and no
#                    locked version is on security/known-bad-versions.tsv
#   known-bad        the deny list has its header, five columns per row, a date and non-empty versions
#   toolchain        mix.exs `elixir: "== X"` is the Elixir version of ELIXIR_IMAGE and RUNTIME_IMAGE (same OTP)
#   image-digest     every image.lock *_IMAGE is name@sha256:<64 hex>, never latest; Dockerfile FROM only via build args
#   install-pins     image.lock has HEX_VERSION and REBAR3_SHA256 and gates/install-tools.sh compares both and fails closed;
#                    gates/deps.sh installs only through it
#   dockerfile       multi-stage, MIX_ENV=prod release, --check-locked, non-root numeric final USER, no ADD url, no unpinned
#                    `mix local.*` (Hex and rebar3 come from gates/install-tools.sh, which checks the pins first)
#   targets          check-fast and verify exist; verify needs check-fast, sbom and audit; check-fast runs format, compile,
#                    lock check, architecture and test; no `mutation` target; every target prints its final ok line;
#                    no recipe line starts with `-` or ends in `|| true` / `|| :`
#   mix-argv         every `mix` invocation of the Makefiles, Dockerfile and gates is parsed into argv: no flag that
#                    weakens the check (--no-deps-check, --no-compile, --only, --exclude ...), no `deps.unlock` outside lock-write
#   offline          the check-fast targets run through ELIXIR_OFFLINE=1; only `deps` and `lock-lock-write` run online;
#                    gates/in-elixir.sh cuts the network, drops capabilities, is read-only, non-root and bounded
#   static-analysis  warnings_as_errors in mix.exs and `--warnings-as-errors` on compile and test, mix format --check-formatted
#   suppressions     @compile, @dialyzer, Code.compiler_options and friends are refused after comments and strings are blanked
#   zones            core / orchestration / shell exist, one module per file named after its path, the core and the
#                    orchestration use only their allowed names (text allowlist; the compiled-code test is the real one)
#   arch-test        the architecture test, its negative fixtures and the compiled-code rules exist and name the zones
#   env-one-place    System.get_env and friends appear only in lib/service/shell/config.ex
#   alert-rules      observability/alerts/<name>.rules.yml + its promtool test, RUNBOOK.md headings, image.lock pin, README table and required-metrics list, and emitted-metrics.yaml agree
#   endpoints        (also the supervision shape: one_for_one on top, rest_for_one over [store, writer]) /healthz /readyz /metrics routes exist; drain flips readiness before the listener stops
#   observability    spans.yaml and emitted-metrics.yaml parse, names follow the grammar, emitted_by files exist, every
#                    declared metric is emitted by the source
#   production-yaml  every `file::test name` names a real test; gates are the Makefile targets; language is elixir
#   test-sources     tests may not halt, stop the VM, skip, exclude, leave a test pending or shell out
#   workflow-paths   the workflow `paths` filters cover every build file and agree between triggers; no schedule; actions
#                    pinned by commit; read-only token; no secrets; ONE job with a timeout of at most 15 minutes and a cache of
#                    .mix-home, deps and _build keyed on mix.exs, mix.lock and image.lock
#   gate-copy        (module tree only) gates/unit-check.sh is byte-identical to scripts/service-elixir-check.sh
#   service-name     production.yaml `name` is the slot or lower kebab-case
#   manifest         (--manifest only) module.json: id == directory, language elixir, every template file matches a placement glob
#   self-count       every rule reached its end
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
manifest=0; only=""; dir=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --manifest) manifest=1; shift ;;
    --only) [ "$#" -ge 2 ] || { echo "usage: service-elixir-check.sh [--manifest] [--only RULE] [unit-dir]" >&2; exit 2; }; only="$2"; shift 2 ;;
    -*) echo "usage: service-elixir-check.sh [--manifest] [--only RULE] [unit-dir]" >&2; exit 2 ;;
    *) dir="$1"; shift ;;
  esac
done
if [ -n "$dir" ]; then d="$dir"; elif [ -d "$here/template" ]; then d="$here/template"; else d="$here"; fi
exec python3 -I -B - "$d" "$manifest" "$only" "$here" "${BASH_SOURCE[0]}" <<'PYEOF'
import fnmatch, json, os, re, subprocess, sys

d, manifest, only, here, selfpath = sys.argv[1], sys.argv[2] == "1", sys.argv[3], sys.argv[4], os.path.abspath(sys.argv[5])
fails = []
RAN_END = set()
RULES = ["files", "readable", "ascii", "secrets", "gitignore", "build-outputs", "closed-world", "exact-pins", "dep-allowlist",
         "lock-reach", "known-bad", "toolchain", "image-digest", "install-pins", "dockerfile", "targets", "mix-argv", "offline",
         "static-analysis", "suppressions", "zones", "arch-test", "env-one-place", "endpoints", "observability", "alert-rules",
         "production-yaml", "test-sources", "workflow-paths", "gate-copy", "service-name", "manifest", "self-count"]
if only and only not in RULES:
    print("unknown rule: " + only, file=sys.stderr)
    sys.exit(2)

# the dependencies the template may declare, with the scope each must have (None = every environment)
DEPS = {"bandit": None, "plug": None, "telemetry": None, "stream_data": ":test", "sbom": ":dev", "hex_core": ":dev"}
OVERRIDES = {"hex_core"}  # a dependency forced past its parent's range, recorded in mix.exs with its reason


# the container CLI as a command word: docker, podman, or a variable-held binary ("$DOCKER", ${DOCKER_BIN}, $(DOCKER) in a recipe); `run`/`create` may follow
# `container` or `compose`; a line continuation between the words is joined before matching
_DK = r"""(?:\bdocker(?:-compose)?|\bpodman|\bnerdctl|"?\$\{?DOCKER\w*\}?"?|\$\(DOCKER\w*\))"""
_DRUN = _DK + r"\s+(?:(?:container|compose)\s+)?(?:run|create)\b"
def _logical(t):
    out, cur, n0 = [], "", 0
    for n, l in enumerate(t.splitlines(), 1):
        if not cur:
            n0 = n
        if l.endswith("\\"):
            cur += l[:-1] + " "
            continue
        out.append((n0, cur + l))
        cur = ""
    if cur:
        out.append((n0, cur))
    return out

def fail(rule, why):
    if not only or only == rule:
        fails.append("FAIL %s: %s" % (rule, why))


def isreg(p):
    return os.path.isfile(p) and not os.path.islink(p)  # a fifo or a link is never opened (it would block or escape)


def rd(rel):
    p = os.path.join(d, rel)
    if not isreg(p):
        return None
    try:
        with open(p, encoding="utf-8") as f:
            return f.read()
    except (OSError, UnicodeDecodeError):
        return None


def walk():
    """Every path under the unit, relative, skipping only the build and cache directories (named by closed-world)."""
    out = []
    for root, dirs, files in os.walk(d):
        dirs[:] = sorted(x for x in dirs if x not in (".git", "_build", "deps", ".mix-home"))
        for n in sorted(files + [x for x in dirs if os.path.islink(os.path.join(root, x))]):
            if root == d and n == "bom.json":
                continue  # `make sbom` output at the unit root, git-ignored (a tracked one fails build-outputs)
            out.append(os.path.relpath(os.path.join(root, n), d))
        for x in dirs:
            if not os.listdir(os.path.join(root, x)):
                out.append(os.path.relpath(os.path.join(root, x), d) + "/")
    return sorted(set(out))


ALL = walk()


# ---- an Elixir lexer: blank comments and string/sigil/charlist CONTENT, keep code and interpolations -------------------
CLOSE = {"(": ")", "[": "]", "{": "}", "<": ">", "/": "/", "|": "|", '"': '"', "'": "'"}


def strip_ex(s, keep=False):
    """Source with comments (and, unless `keep`, string contents) replaced by spaces (newlines kept); `#{...}` interpolations stay code."""
    out, i, n = [], 0, len(s)
    stack = []  # open interpolations: brace depth to return to
    depth = 0

    def blank(a, b):
        out.append(s[a:b] if keep else re.sub(r"[^\n]", " ", s[a:b]))

    def string(i, close, interp):
        """Scan a string body from i (just past the opener) to its closer; return the index past the closer."""
        nonlocal out
        j = i
        while j < n:
            c = s[j]
            if c == "\\":
                blank(j, min(j + 2, n)); j += 2; continue
            if interp and s.startswith("#{", j):
                out.append("  "); j += 2
                dd, k = 1, j
                body = []
                while k < n and dd:
                    if s[k] == "{": dd += 1
                    elif s[k] == "}": dd -= 1
                    if dd: body.append(s[k])
                    k += 1
                out.append(strip_ex("".join(body), keep))  # the interpolated expression is code
                out.append(" "); j = k; continue
            if s.startswith(close, j):
                blank(j, j + len(close)); return j + len(close)
            blank(j, j + 1); j += 1
        return n

    while i < n:
        c = s[i]
        if c == "#":
            j = s.find("\n", i); j = n if j < 0 else j
            out.append(" " * (j - i)); i = j
        elif s.startswith('"""', i) or s.startswith("'''", i):
            q = s[i:i + 3]; out.append(q if keep else "   "); i = string(i + 3, q, q == '"""')
        elif c == '"' or c == "'":
            out.append(c if keep else " "); i = string(i + 1, c, c == '"')
        elif c == "~" and i + 2 < n and s[i + 1].isalpha():
            k = i + 2
            while k < n and s[k].isalpha() and s[k].isupper() is s[i + 1].isupper() and not s[k] in CLOSE: k += 1
            if k < n and s[k] in CLOSE:
                interp = s[i + 1].islower()
                if s.startswith('"""', k) or s.startswith("'''", k):
                    q = s[k:k + 3]; out.append(" " * (k + 3 - i)); i = string(k + 3, q, interp)
                else:
                    out.append(" " * (k + 1 - i)); i = string(k + 1, CLOSE[s[k]], interp)
                while i < n and s[i].isalpha(): out.append(" "); i += 1  # modifiers
            else:
                out.append(c); i += 1
        elif c == "?" and i + 1 < n and (i == 0 or not (s[i - 1].isalnum() or s[i - 1] in "_)]}")) and s[i + 1] not in " \n\t":
            j = i + 3 if s[i + 1] == "\\" else i + 2
            out.append(" " * (j - i)); i = j
        else:
            out.append(c); i += 1
    return "".join(out)


def ex_files(sub):
    return [p for p in ALL if p.startswith(sub + "/") and p.endswith((".ex", ".exs"))]


# ---- parsers ---------------------------------------------------------------------------------------------------------
def kv_lock(text):
    """image.lock / known data: KEY=VALUE lines, comments and blanks skipped; returns (dict, duplicate keys)."""
    out, dup = {}, []
    for line in (text or "").splitlines():
        if not line.strip() or line.startswith("#"):
            continue
        m = re.fullmatch(r"([A-Z][A-Z0-9_]*)=(.*)", line)
        if not m:
            continue
        if m.group(1) in out:
            dup.append(m.group(1))
        out[m.group(1)] = m.group(2)
    return out, dup


def make_rules(*texts):
    """{target: (prereqs, [recipe lines])} over the given Makefile texts (rules, tab-indented recipes, variables skipped)."""
    rules, cur = {}, None
    for text in texts:
        for line in (text or "").splitlines():
            m = re.match(r"^([A-Za-z0-9_.-]+(?: [A-Za-z0-9_.-]+)*)\s*:(?![=:])\s*(.*)$", line)
            if line.startswith("\t") and cur:
                for t in cur:
                    rules[t][1].append(line[1:])
            elif m and not line.startswith(("#", "\t")):
                cur = m.group(1).split()
                for t in cur:
                    if t.startswith(".") and t != ".DEFAULT_GOAL":
                        continue
                    pre = [x for x in m.group(2).split() if not x.startswith("#")] if "#" not in m.group(2) else m.group(2).split("#")[0].split()
                    rules.setdefault(t, ([], []))[0].extend(pre)
            elif not line.strip() or line.startswith("#"):
                continue
            elif not line.startswith("\t"):
                cur = None
    return rules


def mix_deps(text):
    """The `deps` list of mix.exs: [(name, requirement or None, option text)] and the lines that are not a plain tuple."""
    text = strip_ex(text, True)
    code = text
    m = re.search(r"defp?\s+deps\s+do\s*\n\s*\[(.*?)\n\s*\]\s*\n\s*end", code, re.S)
    if not m:
        return None, ["no `deps` function with a list"]
    # a tuple may span lines (a long option list); gather by braces over the ORIGINAL text so the requirement string survives
    start = m.start(1)
    body = text[start:m.end(1)]
    deps, bad = [], []
    i = 0
    while i < len(body):
        if body[i] == "{":
            depth, j = 0, i
            while j < len(body):
                depth += (body[j] == "{") - (body[j] == "}")
                j += 1
                if depth == 0:
                    break
            tup = body[i:j]
            mm = re.fullmatch(r'\{:([a-z_0-9]+),\s*"([^"]*)"(?:,\s*(.*))?\}', tup, re.S)
            if mm:
                deps.append((mm.group(1), mm.group(2), (mm.group(3) or "").strip()))
            else:
                nm = re.match(r"\{:([a-z_0-9]+)", tup)
                deps.append((nm.group(1) if nm else "?", None, tup))
                bad.append(tup.replace("\n", " ")[:80])
            i = j
        else:
            i += 1
    return deps, bad


def parse_lock(text):
    """{name: (version, repo, outer, [(dep, optional)])}, bad lines. One entry per line, in mix.lock's own grammar."""
    ent, bad = {}, []
    lines = text.splitlines()
    if not lines or lines[0] != "%{" or lines[-1] != "}":
        return None, ["not a `%{ ... }` map"]
    for line in lines[1:-1]:
        m = re.fullmatch(r'  "([a-z_0-9]+)": \{:hex, :([a-z_0-9]+), "([^"]+)", "([0-9a-f]{64})", \[([^\]]*)\], \[(.*)\], "([^"]*)", "([0-9a-f]{64})"\},?', line)
        if not m or m.group(1) != m.group(2):
            bad.append(line.strip()[:80])
            continue
        deps = [(x.group(1), x.group(3) == "true") for x in re.finditer(r'\{:([a-z_0-9]+), "[^"]*", \[hex: :([a-z_0-9]+), repo: "[^"]*", optional: (true|false)\]\}', m.group(6))]
        ent[m.group(1)] = (m.group(3), m.group(7), m.group(8), deps)
    return ent, bad


def parse_yaml_list(text):
    """The manifests' subset: `- name: x` then `  key: value` lines; comments and blanks skipped. (items, bad lines)."""
    items, bad = [], []
    for line in text.splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        m = re.fullmatch(r"- name: (.+)", line)
        if m:
            items.append({"name": m.group(1).strip()}); continue
        m = re.fullmatch(r"  ([a-z_]+): (.*)", line)
        if m and items:
            items[-1][m.group(1)] = m.group(2).strip(); continue
        bad.append(line[:60])
    return items, bad


def rule(name):
    """Run a rule body under a guard: a crash is one FAIL naming the rule, never a traceback."""
    def deco(fn):
        try:
            fn()
            RAN_END.add(name)
        except Exception as e:  # noqa: BLE001 - the rule's own crash is a finding
            fail(name, "internal error: %s: %s" % (type(e).__name__, str(e)[:120]))
        return fn
    return deco


MIXEXS = rd("mix.exs") or ""
MIXC = None  # mix.exs with its comments blanked and its strings kept (set once the lexer is defined above)
MIXC = strip_ex(MIXEXS, True)
LOCK = rd("mix.lock") or ""
IMG, IMGDUP = kv_lock(rd("image.lock"))
MAKE = rd("Makefile") or ""
UMK = rd("unit.mk") or ""
RULESET = make_rules(MAKE, UMK)
WF = rd(".github/workflows/elixir-unit.yml") or ""
PROD = rd("production.yaml") or ""

REQUIRED = ["mix.exs", "mix.lock", ".formatter.exs", "Makefile", "unit.mk", "Dockerfile", "image.lock", "production.yaml", "README.md",
            ".gitignore", ".dockerignore", ".editorconfig", ".github/workflows/elixir-unit.yml", "gates/in-elixir.sh", "gates/audit.sh", "gates/deps.sh", "gates/install-tools.sh",
            "gates/unit-check.sh", "observability/alerts/elixir.rules.yml", "observability/alerts/elixir.rules.test.yml", "observability/RUNBOOK.md", "observability/image.lock",
            "observability/spans.yaml", "observability/emitted-metrics.yaml", "security/known-bad-versions.tsv",
            "test/test_helper.exs", "test/support/arch.ex", "test/architecture/architecture_test.exs", "test/architecture/negative_test.exs"]


@rule("files")
def _():
    for f in REQUIRED:
        if not isreg(os.path.join(d, f)):
            fail("files", "missing %s" % f)
    if not IMG:
        fail("files", "image.lock holds no KEY=VALUE pin")
    for dup in IMGDUP:
        fail("files", "image.lock repeats %s" % dup)


@rule("readable")
def _():
    for p in ALL:
        full = os.path.join(d, p.rstrip("/"))
        if os.path.islink(full):
            fail("readable", "%s is a symlink" % p)
        elif p.endswith("/"):
            continue
        elif not os.path.isfile(full):
            fail("readable", "%s is not a regular file" % p)
        else:
            try:
                open(full, encoding="utf-8").read()
            except (OSError, UnicodeDecodeError):
                fail("readable", "%s is not readable UTF-8 text" % p)


@rule("ascii")
def _():
    for p in ALL:
        t = rd(p)
        if t is None:
            continue
        for k, line in enumerate(t.splitlines(), 1):
            if re.search(r"[^\x09\x20-\x7e]", line):
                fail("ascii", "%s:%d holds a non-ASCII or control character" % (p, k)); break


@rule("secrets")
def _():
    needle = "-----BEGIN " + "(?:[A-Z]+ )?PRIVATE KEY"
    for p in ALL:
        t = rd(p)
        if t is not None and re.search(needle, t):
            fail("secrets", "%s holds private key material" % p)


@rule("gitignore")
def _():
    t = rd(".gitignore") or ""
    lines = {x.strip() for x in t.splitlines()}
    for pat in ("_build/", "deps/", ".mix-home/", "bom.json"):
        if pat not in lines:
            fail("gitignore", ".gitignore does not ignore %s" % pat)


@rule("build-outputs")
def _():
    if not os.path.exists(os.path.join(d, ".git")) and subprocess.run(["git", "-C", d, "rev-parse", "--is-inside-work-tree"], capture_output=True).returncode != 0:
        return
    r = subprocess.run(["git", "-C", d, "ls-files", "-z"], capture_output=True)
    if r.returncode != 0:
        return
    for f in r.stdout.decode("utf-8", "replace").split("\0"):
        if re.match(r"(?:_build|deps|\.mix-home)/|bom\.json$", f):
            fail("build-outputs", "%s is tracked: a build output or cache must not be committed" % f)


KNOWN_DIRS = ("lib/service/core/", "lib/service/orchestration/", "lib/service/shell/", "test/core/", "test/orchestration/", "test/shell/",
              "test/architecture/", "test/support/")
KNOWN_FILES = set(REQUIRED) | {"lib/service/"}


@rule("closed-world")
def _():
    for p in ALL:
        if p in KNOWN_FILES or p.startswith(KNOWN_DIRS) or p.endswith("/"):
            if p.startswith(KNOWN_DIRS) and not p.endswith((".ex", ".exs")):
                fail("closed-world", "%s is not an Elixir source in a source directory" % p)
            continue
        fail("closed-world", "%s is not a known file of this unit (refused by name)" % p)


@rule("exact-pins")
def _():
    deps, bad = mix_deps(MIXEXS)
    if deps is None:
        fail("exact-pins", bad[0]); return
    m = re.search(r'elixir:\s*"([^"]*)"', MIXC)
    if not m or not re.fullmatch(r"== \d+\.\d+\.\d+", m.group(1)):
        fail("exact-pins", "mix.exs `elixir:` must be an exact `== X.Y.Z` requirement")
    for name, req, opts in deps:
        if req is None:
            fail("exact-pins", "dependency %s is not a plain {:name, \"== x.y.z\", opts} tuple: %s" % (name, opts[:60])); continue
        if not re.fullmatch(r"== \d+\.\d+\.\d+", req):
            fail("exact-pins", "dependency %s requirement %r is not an exact `== X.Y.Z`" % (name, req))
        if re.search(r"\b(git|github|path|in_umbrella|repo|organization|hex|branch|tag|ref|system_env|compile|env|manager):", opts):
            fail("exact-pins", "dependency %s carries a source or build option that moves what is fetched" % name)
        if re.search(r"override:\s*true", opts) and name not in OVERRIDES:
            fail("exact-pins", "dependency %s overrides the resolver: only %s may" % (name, ", ".join(sorted(OVERRIDES))))
    if re.search(r"\bdeps_path\b|\blockfile:|\bhex_core_repos|\bdeps_dir", MIXC):
        fail("exact-pins", "mix.exs moves the deps path or the lockfile")


@rule("dep-allowlist")
def _():
    deps, _bad = mix_deps(MIXEXS)
    for name, req, opts in deps or []:
        if name not in DEPS:
            fail("dep-allowlist", "dependency %s is not on the allowlist (%s)" % (name, ", ".join(sorted(DEPS)))); continue
        scope = re.search(r"only:\s*(:\w+)", opts)
        want = DEPS[name]
        if (scope.group(1) if scope else None) != want:
            fail("dep-allowlist", "dependency %s must have scope %s, has %s" % (name, want or "all environments", scope.group(1) if scope else "all environments"))
    if deps is not None:
        have = {x[0] for x in deps}
        for name in ("bandit", "plug", "telemetry", "stream_data"):
            if name not in have:
                fail("dep-allowlist", "required dependency %s is not declared" % name)


KB = rd("security/known-bad-versions.tsv") or ""


@rule("known-bad")
def _():
    rows = [x for x in KB.splitlines() if x.strip() and not x.startswith("#")]
    if not rows or rows[0].split("\t") != ["package", "versions", "advisory", "added", "source"]:
        fail("known-bad", "security/known-bad-versions.tsv lacks the header `package versions advisory added source` (tab-separated)"); return
    for r in rows[1:]:
        c = r.split("\t")
        if len(c) != 5:
            fail("known-bad", "row has %d columns, not 5: %s" % (len(c), r[:60])); continue
        if not re.fullmatch(r"[a-z_0-9]+", c[0]) or not all(re.fullmatch(r"\d+\.\d+\.\d+(?:-[0-9A-Za-z.]+)?", v) for v in c[1].split(",")):
            fail("known-bad", "package or versions malformed in row: %s" % r[:60])
        if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", c[3]) or not c[2].strip() or not c[4].strip():
            fail("known-bad", "date, advisory or source malformed in row: %s" % r[:60])


@rule("lock-reach")
def _():
    ent, bad = parse_lock(LOCK)
    if ent is None:
        fail("lock-reach", "mix.lock does not parse: %s" % bad[0]); return
    for b in bad:
        fail("lock-reach", "mix.lock line outside the Hex grammar (a git or path entry, a short checksum, a custom repo): %s" % b)
    for name, (ver, repo, outer, _deps) in ent.items():
        if repo != "hexpm":
            fail("lock-reach", "%s is locked from repo %r, not hexpm" % (name, repo))
    deps, _b = mix_deps(MIXEXS)
    declared = {x[0]: (x[1] or "").replace("== ", "") for x in deps or []}
    for name, ver in declared.items():
        if name not in ent:
            fail("lock-reach", "declared dependency %s is not locked" % name)
        elif ent[name][0] != ver:
            fail("lock-reach", "%s is locked at %s but mix.exs declares %s" % (name, ent[name][0], ver))
    reach, todo = set(), [x for x in declared if x in ent]
    while todo:
        n = todo.pop()
        if n in reach:
            continue
        reach.add(n)
        todo += [x for x, opt in ent[n][3] if x in ent and not opt]
    for name in ent:
        if name not in reach and name not in declared:
            fail("lock-reach", "%s is locked but no declared dependency needs it" % name)
    for r in [x for x in KB.splitlines() if x.strip() and not x.startswith("#")][1:]:
        c = r.split("\t")
        if len(c) == 5 and c[0] in ent and ent[c[0]][0] in c[1].split(","):
            fail("lock-reach", "%s %s is on the known-bad list (%s)" % (c[0], ent[c[0]][0], c[2]))


def tag_version(image):
    m = re.fullmatch(r"elixir:(\d+\.\d+\.\d+)-otp-(\d+)(-slim)?@sha256:[0-9a-f]{64}", image or "")
    return (m.group(1), m.group(2), bool(m.group(3))) if m else None


@rule("toolchain")
def _():
    m = re.search(r'elixir:\s*"== (\d+\.\d+\.\d+)"', MIXC)
    b, r = tag_version(IMG.get("ELIXIR_IMAGE")), tag_version(IMG.get("RUNTIME_IMAGE"))
    if not b:
        fail("toolchain", "ELIXIR_IMAGE is not elixir:X.Y.Z-otp-N@sha256:<digest>"); return
    if not r:
        fail("toolchain", "RUNTIME_IMAGE is not elixir:X.Y.Z-otp-N[-slim]@sha256:<digest>"); return
    if not m or m.group(1) != b[0]:
        fail("toolchain", "mix.exs elixir requirement does not equal the ELIXIR_IMAGE version %s" % b[0])
    if (r[0], r[1]) != (b[0], b[1]):
        fail("toolchain", "RUNTIME_IMAGE is Elixir %s / OTP %s, the build image is %s / %s" % (r[0], r[1], b[0], b[1]))
    if b[2]:
        fail("toolchain", "ELIXIR_IMAGE must be the full image (the slim one ships no CA certificates, Hex cannot be installed)")
    if not r[2]:
        fail("toolchain", "RUNTIME_IMAGE must be the slim variant")


@rule("image-digest")
def _():
    for k in ("ELIXIR_IMAGE", "RUNTIME_IMAGE", "OSV_IMAGE"):
        v = IMG.get(k)
        if v is None:
            fail("image-digest", "image.lock lacks %s" % k)
        elif not re.fullmatch(r"[a-z0-9][a-z0-9./_:-]*@sha256:[0-9a-f]{64}", v) or re.search(r":latest(@|$)", v):
            fail("image-digest", "%s is not name@sha256:<64 hex> (or is latest): %s" % (k, v[:70]))
    df = rd("Dockerfile") or ""
    args = set(re.findall(r"^ARG (\w+)", df, re.M))
    for img in re.findall(r"^FROM\s+(\S+)", df, re.M):
        mm = re.fullmatch(r"\$\{(\w+)\}", img)
        if not mm or mm.group(1) not in args or mm.group(1) not in IMG:
            fail("image-digest", "Dockerfile FROM %s is not a build arg that image.lock pins" % img)


@rule("install-pins")
def _():
    if not re.fullmatch(r"\d+\.\d+\.\d+", IMG.get("HEX_VERSION", "")):
        fail("install-pins", "image.lock HEX_VERSION is missing or not X.Y.Z")
    if not re.fullmatch(r"[0-9a-f]{64}", IMG.get("REBAR3_SHA256", "")):
        fail("install-pins", "image.lock REBAR3_SHA256 is missing or not 64 hex")
    t = rd("gates/install-tools.sh") or ""
    code = "\n".join(x for x in t.splitlines() if not x.lstrip().startswith("#"))
    if "s/^HEX_VERSION=//p" not in code or "s/^REBAR3_SHA256=//p" not in code:
        fail("install-pins", "gates/install-tools.sh does not read HEX_VERSION and REBAR3_SHA256 from image.lock")
    if not re.search(r'\[ "\$got" = "\$want_rebar" \] \|\| \{[^}]*exit 1', code):
        fail("install-pins", "gates/install-tools.sh does not fail closed on a rebar3 checksum mismatch")
    if not re.search(r'archives/hex-\$want_hex"? \]; then echo[^;]*>&2; exit 1', code):
        fail("install-pins", "gates/install-tools.sh does not fail closed on a Hex version mismatch")
    if "set -eu" not in code:
        fail("install-pins", "gates/install-tools.sh does not run under set -eu")
    d_code = "\n".join(x for x in (rd("gates/deps.sh") or "").splitlines() if not x.lstrip().startswith("#"))
    if "sh gates/install-tools.sh" not in d_code or re.search(r"mix local\.", d_code):
        fail("install-pins", "gates/deps.sh must install Hex and rebar3 only through gates/install-tools.sh")


@rule("dockerfile")
def _():
    df = rd("Dockerfile") or ""
    code = [x for x in df.splitlines() if not x.lstrip().startswith("#")]
    froms = [i for i, x in enumerate(code) if x.startswith("FROM ")]
    if len(froms) < 2:
        fail("dockerfile", "not multi-stage (build and runtime)")
    if not any("MIX_ENV=prod" in x for x in code):
        fail("dockerfile", "the build does not set MIX_ENV=prod")
    if not any(re.search(r"\bmix release\b", x) for x in code):
        fail("dockerfile", "the build does not run `mix release`")
    if not any("--check-locked" in x for x in code):
        fail("dockerfile", "the build does not fetch with `mix deps.get ... --check-locked`")
    users = [x.split(None, 1)[1].strip() for x in code[froms[-1]:] if x.startswith("USER ")] if froms else []
    if not users or not re.fullmatch(r"(?!0)\d+(:\d+)?", users[-1]):
        fail("dockerfile", "the final stage does not end as a non-root numeric USER")
    for x in code:
        if re.match(r"ADD\s+https?://", x):
            fail("dockerfile", "ADD of a URL: %s" % x[:60])
    for x in code:
        if re.search(r"\bmix\s+local\.", x):
            fail("dockerfile", "the Dockerfile runs an unpinned `mix local.*`: install Hex and rebar3 through gates/install-tools.sh: %s" % x[:60])
    if not any(re.search(r"\bsh gates/install-tools\.sh\b", x) and x.startswith("RUN") for x in code):
        fail("dockerfile", "the build does not RUN gates/install-tools.sh before it fetches packages")
    if not any(x.startswith("COPY") and "install-tools.sh" in x for x in code) or not any(x.startswith("COPY") and "image.lock" in x for x in code):
        fail("dockerfile", "the build does not COPY gates/install-tools.sh and image.lock (the pins it checks)")
    if not any(x.startswith("STOPSIGNAL SIGTERM") for x in code):
        fail("dockerfile", "no STOPSIGNAL SIGTERM (the drain starts on SIGTERM)")


def recipe_text(t):
    return "\n".join(RULESET.get(t, ([], []))[1])


@rule("targets")
def _():
    for t in ("check-fast", "verify", "preflight"):
        if t not in RULESET:
            fail("targets", "no `%s` target" % t)
    if "mutation" in RULESET:
        fail("targets", "a `mutation` target exists but no mutation score is claimed")
    ver = RULESET.get("verify", ([], []))[0]
    for need in ("check-fast", "sbom", "audit"):
        if need not in ver:
            fail("targets", "verify does not depend on %s" % need)
    cf = recipe_text("check-fast")
    m = re.search(r"\$\(MAKE\)[^\n]*? -C \$\(UNIT_DIR\) ([a-z -]+)", cf)
    steps = (m.group(1).split() if m else [])
    for need in ("fmt-check", "compile", "lock-check", "architecture", "test"):
        if need not in steps:
            fail("targets", "check-fast does not run %s" % need)
    if re.search(r"rm -rf [^\n]*_build(?!/\*/lib/service)", cf):
        fail("targets", "check-fast removes the whole _build: only this application's own build (_build/*/lib/service) may go, the compiled dependencies are cached")
    if "preflight" not in RULESET.get("check-fast", ([], []))[0]:
        fail("targets", "check-fast does not depend on preflight")
    for t, (_pre, rec) in RULESET.items():
        if t in ("preflight",) or t.startswith("."):
            continue
        if not rec or not re.fullmatch(r'@echo "%s: ok(?: \(.*\))?"' % re.escape(t), rec[-1]):
            fail("targets", "target %s does not end with its own `<target>: ok` line" % t)
        for r in rec:
            if r.startswith("-") or r.startswith("@-") or re.search(r"\|\|\s*(true|:)\s*$", r):
                fail("targets", "target %s has a recipe line that cannot fail: %s" % (t, r[:60]))


MIX_OK_TASKS = {"format", "compile", "test", "deps.get", "deps.compile", "xref", "sbom.cyclonedx", "release", "local.hex", "local.rebar", "deps.unlock"}
MIX_BAD_FLAGS = {"--no-deps-check", "--no-elixir-version-check", "--no-archives-check", "--no-compile", "--no-start", "--no-warnings-as-errors",
                 "--no-validate-compile-env", "--unlock"}
MIX_TEST_BAD = ("--only", "--exclude", "--include", "--stale", "--failed", "--max-failures", "--seed")


def mix_invocations(text):
    out = []
    for line in text.splitlines():
        for seg in re.split(r"&&|;|\|\||\n", line):
            m = re.search(r"(?:^|\s)mix\s+([a-z][a-z.]*)((?:\s+[^\s'\"&;|]+)*)", seg)
            if m:
                out.append((m.group(1), m.group(2).split()))
    return out


@rule("mix-argv")
def _():
    srcs = [("Makefile", MAKE), ("unit.mk", UMK), ("Dockerfile", rd("Dockerfile") or ""), ("gates/deps.sh", "\n".join(x for x in (rd("gates/deps.sh") or "").splitlines() if not x.lstrip().startswith("#"))),
            ("gates/install-tools.sh", "\n".join(x for x in (rd("gates/install-tools.sh") or "").splitlines() if not x.lstrip().startswith("#")))]
    for name, t in srcs:
        lines = "\n".join(x for x in t.splitlines() if not x.lstrip().startswith("#"))
        for task, args in mix_invocations(lines):
            if task not in MIX_OK_TASKS:
                fail("mix-argv", "%s runs `mix %s`, which is not an allowed task" % (name, task))
            for a in args:
                if a in MIX_BAD_FLAGS or (task == "test" and a.split("=")[0] in MIX_TEST_BAD):
                    fail("mix-argv", "%s runs `mix %s` with %s, which narrows or weakens the check" % (name, task, a))
    for t, (_p, rec) in RULESET.items():
        if t != "lock-write" and any("deps.unlock" in r for r in rec):
            fail("mix-argv", "target %s runs deps.unlock: only lock-write may change the lock" % t)
    if "--check-locked" not in recipe_text("lock-check"):
        fail("mix-argv", "lock-check does not run `mix deps.get --check-locked`")


OFFLINE_TARGETS = ("fmt-check", "compile", "lock-check", "architecture", "test", "offline-test", "sbom")


@rule("offline")
def _():
    if not re.search(r"^OFFLINE := ELIXIR_OFFLINE=1$", UMK, re.M):
        fail("offline", "unit.mk does not define OFFLINE := ELIXIR_OFFLINE=1")
    for t in OFFLINE_TARGETS:
        rec = RULESET.get(t, ([], []))[1]
        runs = [r for r in rec if "$(IN)" in r]
        if not runs:
            fail("offline", "target %s runs nothing through $(IN)" % t)
        for r in runs:
            if "$(OFFLINE)" not in r:
                fail("offline", "target %s has an in-container run without $(OFFLINE): %s" % (t, r[:50]))
    online = [t for t, (_p, rec) in RULESET.items() if any(re.search(r"deps\.get(?! --check-locked)|local\.hex|gates/deps\.sh|gates/install-tools\.sh|deps\.unlock", r) for r in rec)]
    for t in online:
        if t not in ("deps", "lock-write"):
            fail("offline", "target %s fetches code online: only deps and lock-write may" % t)
    t = rd("gates/in-elixir.sh") or ""
    code = "\n".join(x for x in t.splitlines() if not x.lstrip().startswith("#"))
    for must, why in (("--network none", "cut the network"), ("--cap-drop ALL", "drop every capability"), ("--read-only", "mount the root filesystem read-only"),
                      ("no-new-privileges", "forbid privilege gain"), ("--pids-limit", "bound the process count"), ("--cpus", "bound the cpu"),
                      ("--memory", "bound the memory"), ("--user", "run as a non-root user"), ("HEX_OFFLINE=1", "set HEX_OFFLINE")):
        if must not in code:
            fail("offline", "gates/in-elixir.sh does not %s (%s)" % (why, must))
    if re.search(r"--privileged|--network host|-v /var/run/docker\.sock", code):
        fail("offline", "gates/in-elixir.sh grants the container more than it needs")
    if "set -euo pipefail" not in code:
        fail("offline", "gates/in-elixir.sh does not run under set -euo pipefail")
    if not re.search(r"\^\[a-z0-9\]\[a-z0-9\./_:-\]\*@sha256:\[0-9a-f\]\{64\}\$", code):
        fail("offline", "gates/in-elixir.sh does not refuse an image that is not digest-pinned")
    # container cleanup: every `docker run` carries a --cidfile whose path lies under no -v/--mount source (a container could write another
    # container's id there); the only `docker rm` is `docker rm -f "$id"` of the id read from that file, validated as 64 hex digits first; the exit
    # trap (INT and TERM too, the client in the background so a signal is not deferred) is what runs it
    for grel in sorted(os.path.join("gates", n) for n in (os.listdir(os.path.join(d, "gates")) if os.path.isdir(os.path.join(d, "gates")) else []) if n.endswith(".sh") and n != "unit-check.sh"):
        gcode = "\n".join(x for x in (rd(grel) or "").splitlines() if not x.lstrip().startswith("#"))
        gcodej = re.sub(r"\\\n[ \t]*", " ", gcode)
        mnt = set(re.findall(r'(?:-v|--mount)[ =]+"?\$\{?(\w+)', gcode))
        for m in re.finditer(_DRUN, gcodej):
            stmt = gcodej[m.start():]
            e = re.search(r"\n(?=[^ \t])", stmt)
            stmt = stmt[:e.start()] if e else stmt
            cf = re.findall(r'--cidfile[ =]+"?\$\{?(\w+)', stmt)
            if "compose" in m.group(0):
                fail("offline", grel + ": a `docker compose run` can never comply: it has no way to record its container id, so nothing could remove it by id; use `docker run --cidfile`")
            if not cf:
                fail("offline", grel + ": a `docker run` without --cidfile (a timeout or a signal would leave its container running)")
            for v in cf:
                if v in mnt or v in ("unit", "home", "work", "src"):
                    fail("offline", grel + ": the --cidfile path is under a mounted directory ($" + v + "): code in a container could write another container's id there")
        for m in re.finditer(_DK + r"\s+(?:container\s+|image\s+|volume\s+|network\s+|system\s+)?(rm|rmi|kill|stop|prune|pause)\b[^\n]*", gcodej):
            if m.group(0).split("&&")[0].split(";")[0].strip() != 'docker rm -f "$id" >/dev/null 2>&1':
                fail("offline", grel + ": `" + m.group(0)[:60] + "` removes a docker object other than the id read from its own --cidfile")
        if re.search(r"docker rm\b", gcode) and not re.search(r'\[\[ \$id =~ \^\[0-9a-f\]\{64\}\$ \]\]', gcode):
            fail("offline", grel + ": `docker rm` without the one-line 64-hex validation of the id read from the cidfile")
        if grel == "gates/audit.sh" and ("trap cleanup_cid EXIT" not in gcode or "\"${cmd[@]}\" <&0 &\nchild=$!\ntrap 'fwd TERM 143' TERM\ntrap 'fwd TERM 130' INT\nrc=0; wait \"$child\" || rc=$?\nexit \"$rc\"" not in gcode
                                  or 'kill -"$1" "$child"' not in gcode or 'timeout "${AUDIT_TIMEOUT' not in gcode or ':/src:ro"' not in gcode or "trap 'exit \"$2\"' TERM INT" not in gcode):
            fail("offline", "gates/audit.sh does not remove its scanner container on every exit (EXIT trap, the client in the background with its signal forwarded, an inner timeout, the unit mounted read-only)")
    # a `docker run` in a make recipe has no cleanup and no signal forwarding: containers run only through a gates/*.sh script that removes its own by id
    for mk, mt in (("Makefile", MAKE), ("unit.mk", UMK)):
        for mn, ml in _logical(mt):
            if not ml.lstrip().startswith("#") and re.search(_DRUN, ml):
                fail("offline", "%s:%d: a `docker run` in a make recipe (no cidfile, no cleanup, no signal forwarding): run containers only through a gates/*.sh script that removes its own container by id" % (mk, mn))
    if "trap cleanup_cid EXIT" not in code or "trap 'exit 130' INT TERM" not in code or "\"${cmd[@]}\" <&0 &\nchild=$!\ntrap 'fwd TERM 143' TERM\ntrap 'fwd TERM 130' INT\nrc=0; wait \"$child\" || rc=$?\nexit \"$rc\"" not in code or 'kill -"$1" "$child"' not in code:
        fail("offline", "gates/in-elixir.sh does not remove its container on every exit (EXIT, INT and TERM traps; the client in the background, its signal forwarded)")


@rule("static-analysis")
def _():
    if not re.search(r"elixirc_options:\s*\[[^\]]*warnings_as_errors:\s*true", MIXC):
        fail("static-analysis", "mix.exs does not set elixirc_options: [warnings_as_errors: true]")
    if re.search(r"warnings_as_errors:\s*false", MIXC):
        fail("static-analysis", "mix.exs sets warnings_as_errors: false")
    if "--warnings-as-errors" not in recipe_text("compile"):
        fail("static-analysis", "the compile target does not pass --warnings-as-errors")
    if "--warnings-as-errors" not in recipe_text("test"):
        fail("static-analysis", "the test target does not pass --warnings-as-errors")
    if "--check-formatted" not in recipe_text("fmt-check"):
        fail("static-analysis", "the fmt-check target does not run mix format --check-formatted")
    fm = rd(".formatter.exs") or ""
    if "inputs:" not in fm or "{lib,test}/**/*.{ex,exs}" not in fm:
        fail("static-analysis", ".formatter.exs does not cover lib and test")
    if re.search(r"import_deps|locals_without_parens|subdirectories", fm):
        fail("static-analysis", ".formatter.exs loosens the formatter beyond inputs and line_length")


SUPPRESS = [r"@compile\b", r"@dialyzer\b", r"Code\.(?:put_compiler_option|compiler_options)", r":elixir_compiler", r"@on_load\b",
            r"@external_resource\b", r"Mix\.install", r"Code\.(?:eval|compile)_(?:string|quoted|file)\b.*:warnings", r"@impl\s+false"]


def all_src():
    return [p for p in ALL if p.endswith((".ex", ".exs")) and p.startswith(("lib/", "test/", "mix.exs"))] + [p for p in ("mix.exs", ".formatter.exs") if p in ALL]


@rule("suppressions")
def _():
    for p in all_src():
        t = rd(p)
        if t is None:
            continue
        code = strip_ex(t)
        for pat in SUPPRESS:
            m = re.search(pat, code)
            if m:
                fail("suppressions", "%s:%d uses %s, which weakens or hides a compiler check" % (p, code[:m.start()].count("\n") + 1, m.group(0)))


def module_names(code):
    return re.findall(r"^\s*defmodule\s+([A-Z][A-Za-z0-9_.]*)\s+do", code, re.M)


def camel(path):
    return "".join(x.capitalize() for x in path.split("_"))


CORE_BAN = [r"\bSystem\.", r"\bIO\.", r"\bFile\.", r":os\.", r"\bProcess\.", r"\bTask\b", r"\bAgent\b", r"\bGenServer\b", r"\bSupervisor\b", r"\bApplication\.",
            r"\bLogger\b", r"\bDateTime\.", r"\bNaiveDateTime\.", r"\bDate\.", r"\bTime\.", r":rand\b", r":crypto\b", r"\bEnum\.random", r"\bspawn", r"\bsend\(",
            r":ets\b", r":erlang\.(?:system_time|monotonic_time|unique_integer|make_ref)", r"\bmake_ref\(", r"\bService\.(?:Orchestration|Shell)\b",
            r"\bPlug\b", r"\bBandit\b", r":telemetry\.", r"\buse\s+", r"\bapply\(", r"\bimport\s", r"\bEnum\.(?:random|shuffle|take_random)\b", r"\bString\.to_(?:existing_)?atom\b", r"\bself\(", r"\bnode\(",
            r":erlang\.(?:timestamp|universaltime|localtime|date|time|whereis|start_timer|node|binary_to_atom|list_to_atom)\b", r"\balias\s+Service\.(?:Orchestration|Shell)"]
ORCH_BAN = [r"\bSystem\.", r"\bIO\.", r"\bFile\.", r":os\.", r"\bApplication\.", r"\bLogger\.", r"\bService\.Shell\b", r"\bPlug\b", r"\bBandit\b",
            r":telemetry\.", r"\bThousandIsland\b", r":gen_tcp\b", r":inet\b", r":httpc\b", r":crypto\b", r"\bProcess\.sleep"]


@rule("zones")
def _():
    for z in ("core", "orchestration", "shell"):
        fs = ex_files("lib/service/" + z)
        if not fs:
            fail("zones", "zone %s has no source under lib/service/%s" % (z, z)); continue
        for p in fs:
            t = rd(p) or ""
            code = strip_ex(t)
            mods = module_names(code)
            want = "Service.%s.%s" % (z.capitalize(), camel(os.path.basename(p)[:-3]))
            if len(mods) != 1 or mods[0] != want:
                fail("zones", "%s must define exactly module %s, defines %s" % (p, want, mods or "none"))
            ban = CORE_BAN if z == "core" else ORCH_BAN if z == "orchestration" else []
            for pat in ban:
                m = re.search(pat, code)
                if m:
                    fail("zones", "%s:%d (zone %s) uses %s" % (p, code[:m.start()].count("\n") + 1, z, m.group(0).strip()))
    for p in ALL:
        if p.startswith("lib/") and p.endswith((".ex", ".exs")) and not p.startswith(("lib/service/core/", "lib/service/orchestration/", "lib/service/shell/")):
            fail("zones", "%s is outside the three zones" % p)


@rule("arch-test")
def _():
    t = rd("test/architecture/architecture_test.exs") or ""
    for need in ("Arch.zone", ":core", ":orchestration", ":shell", "Arch.application_modules", "Service.Shell.Config"):
        if need not in t:
            fail("arch-test", "architecture_test.exs does not mention %s" % need)
    a = strip_ex(rd("test/support/arch.ex") or "")
    for need in (":beam_lib.chunks", "[:imports]", "@pure", "@erlang_effects", "@core_erlang_pure", "@impure_functions", "@env_readers", "Service.Shell.Config"):
        if need not in a:
            fail("arch-test", "test/support/arch.ex does not hold %s (the compiled-code rules)" % need)
    for need in ("{List, :to_atom}", "{List, :to_existing_atom}", "{Enum, :random}", "{String, :to_atom}"):
        if need not in a:
            fail("arch-test", "test/support/arch.ex does not deny %s at function level" % need)
    n = rd("test/architecture/negative_test.exs") or ""
    fam = re.search(r"@core_families \[(.*?)\n  \]", n, re.S)
    if not fam or len(re.findall(r"^    \{\"[^\"]+\"", fam.group(1), re.M)) < 30:
        fail("arch-test", "negative_test.exs plants fewer than 30 core violation families")
    for need in ("judge_source", "the honest core module stays clean", "orchestration violation caught", "outside Service.Shell.Config", "stay clean in the core"):
        if need not in n:
            fail("arch-test", "negative_test.exs lacks %r" % need)
    if "xref graph --format cycles" not in recipe_text("architecture"):
        fail("arch-test", "the architecture target does not run `mix xref graph --format cycles`")
    if "test/architecture" not in recipe_text("architecture"):
        fail("arch-test", "the architecture target does not run test/architecture")


ENV_PAT = r"\bSystem\.(?:get_env|fetch_env!?|put_env|delete_env)\b|\bApplication\.(?:get_env|fetch_env!?|put_env)\b|:os\.(?:getenv|putenv)\b"


@rule("env-one-place")
def _():
    for p in all_src():
        if p in ("lib/service/shell/config.ex",) or p.startswith("test/"):
            continue
        code = strip_ex(rd(p) or "")
        m = re.search(ENV_PAT, code)
        if m:
            fail("env-one-place", "%s:%d reads the environment (%s); only lib/service/shell/config.ex may" % (p, code[:m.start()].count("\n") + 1, m.group(0)))
    c = strip_ex(rd("lib/service/shell/config.ex") or "")
    if len(re.findall(r"System\.get_env\(\)", c)) != 1:
        fail("env-one-place", "config.ex must call System.get_env() exactly once (from_environment)")


@rule("endpoints")
def _():
    r = strip_ex(rd("lib/service/shell/router.ex") or "")
    raw = rd("lib/service/shell/router.ex") or ""
    for route in ("healthz", "readyz", "metrics", "balance", "deposit", "withdraw"):
        if not re.search(r'dispatch\("(?:GET|POST)", \["%s"\]' % route, raw):
            fail("endpoints", "router.ex has no dispatch clause for /%s" % route)
    if "traceparent" not in raw:
        fail("endpoints", "router.ex does not handle the traceparent header")
    s = strip_ex(rd("lib/service/shell/server.ex") or "")
    m = re.search(r"def drain\(.*?\n  end\n", s, re.S)
    if not m or "Lifecycle.drain" not in m.group(0) or "Process.sleep" not in m.group(0) or m.group(0).index("Lifecycle.drain") > m.group(0).index("Process.sleep"):
        fail("endpoints", "server.ex drain/3 must flip readiness (Lifecycle.drain) before it waits")
    if not re.search(r"Supervisor\.init\(children, strategy: :one_for_one\)", s) or not re.search(r"\[strategy: :rest_for_one\]", s):
        fail("endpoints", "server.ex supervision: the top level must be :one_for_one with a nested :rest_for_one over [store, writer] (a flat :rest_for_one restarts the journal when metrics crash)")
    if "shutdown_timeout" not in s:
        fail("endpoints", "server.ex does not give the listener a shutdown_timeout (requests in flight would be cut)")
    a = strip_ex(rd("lib/service/shell/application.ex") or "")
    m = re.search(r"def prep_stop\(.*?\n  end\n", a, re.S)
    if not m or "Server.drain" not in m.group(0):
        fail("endpoints", "application.ex prep_stop/1 does not call Server.drain (SIGTERM would not drain)")
    # inside the /readyz clause itself: another reader of the flag (the svc_ready series) must not satisfy this
    if not re.search(r'defp dispatch\("GET", \["readyz"\][^\n]*\n(?:(?!\n  defp ).)*?Lifecycle\.ready\?', raw, re.S):
        fail("endpoints", "/readyz does not consult readiness")


@rule("observability")
def _():
    lib = "\n".join(rd(p) or "" for p in ex_files("lib"))
    for fname, kind in (("observability/spans.yaml", "span"), ("observability/emitted-metrics.yaml", "metric")):
        t = rd(fname)
        if t is None:
            fail("observability", "%s is missing" % fname); continue
        items, bad = parse_yaml_list(t)
        for b in bad:
            fail("observability", "%s: a line outside the manifest grammar: %s" % (fname, b))
        if not items:
            fail("observability", "%s declares nothing" % fname)
        seen = set()
        for it in items:
            nm = it["name"]
            if nm in seen:
                fail("observability", "%s declares %s twice" % (fname, nm))
            seen.add(nm)
            if kind == "metric":
                if not re.fullmatch(r"svc_[a-z0-9_]+", nm):
                    fail("observability", "metric name %r does not match svc_[a-z0-9_]+" % nm)
                if it.get("type") not in ("counter", "gauge"):
                    fail("observability", "metric %s has type %r, not counter or gauge" % (nm, it.get("type")))
                if not re.fullmatch(r"\[([a-z_]+(, [a-z_]+)*)?\]", it.get("labels", "")):
                    fail("observability", "metric %s labels are not a closed [a, b] list" % nm)
                if nm not in lib:
                    fail("observability", "metric %s is declared but no source emits it" % nm)
            else:
                if not re.fullmatch(r"svc\.[a-z_]+|http route", nm):
                    fail("observability", "span name %r does not match svc.<name> or `http route`" % nm)
                eb = it.get("emitted_by", "")
                if not eb or not isreg(os.path.join(d, eb)):
                    fail("observability", "span %s: emitted_by %r is not a file" % (nm, eb))
    if "svc_build_info" not in (rd("observability/emitted-metrics.yaml") or ""):
        fail("observability", "svc_build_info is not declared")


def test_names(path):
    t = rd("test/" + path)
    if t is None:
        return None
    return {m.group(2) for m in re.finditer(r'^\s*(test|property)\s+"((?:[^"\\]|\\.)*)"', t, re.M)} | {m.group(2) for m in re.finditer(r'^\s*(test|property)\s+(?:"""|~S)', t, re.M) if False}


def test_names_plain(path):
    t = rd("test/" + path)
    if t is None:
        return None
    return {m.group(1) for m in re.finditer(r'^\s*(?:test|property)\s+"((?:[^"\\]|\\.)*)"', t, re.M)}


# ---- alert-rules: this module SHIPS alert rules, so observability/ is a closed set of files and a rules file is REQUIRED (deleting
# observability/alerts/ is RED); its sibling test, the digest-pinned promtool image, the RUNBOOK headings (an alert's runbook annotation
# must point at its OWN heading), the per-alert severity and firing + quiet cases, the series each rule selects (declared in
# emitted-metrics.yaml AND in the README's required-metrics list) and the README alert table must all agree


def _alert_rules():
    bad = []
    top = sorted(os.listdir(os.path.join(d, "observability"))) if os.path.isdir(os.path.join(d, "observability")) else []
    bad += ["observability/%s is outside the allowlist" % n for n in top
            if n not in ("emitted-metrics.yaml", "spans.yaml", "image.lock", "RUNBOOK.md", "alerts")]
    adir = os.path.join(d, "observability", "alerts")
    anames = sorted(os.listdir(adir)) if os.path.isdir(adir) else []
    bad += ["observability/alerts/%s is not <name>.rules.yml or <name>.rules.test.yml" % n for n in anames
            if not re.fullmatch(r"[a-z-]+\.rules(\.test)?\.yml", n) or not os.path.isfile(os.path.join(adir, n))]
    rules = [n for n in anames if re.fullmatch(r"[a-z-]+\.rules\.yml", n)]
    tests = [n for n in anames if re.fullmatch(r"[a-z-]+\.rules\.test\.yml", n)]
    def yl(src):
        return [(len(x) - len(x.lstrip()), x.strip()) for x in src.splitlines() if x.strip() and not x.lstrip().startswith("#")]
    def test_cases(tl):
        """(alertname, fired) per alert_rule_test item, whatever the key order inside the item"""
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
                        rest = re.sub(r"(^|\s)#.*", "", tx[len("exp_alerts:"):]).strip()  # an inline comment is cut at the first " #"
                        nxt = tl[k2 + 1] if k2 + 1 < len(tl) else (0, "")
                        if re.fullmatch(r"\[\s*\]", rest): fired = False
                        elif rest.startswith("[") or (rest == "" and nxt[1].startswith("- ") and nxt[0] >= ii + 2): fired = True
                        else: fired = None  # bare, null or ~: promtool reads them as "no alerts" but the module wants a stated quiet case
                if name is not None: out.append((name, fired))
            i = k
        return out
    def rule_items(src):
        """per rule list item (after `rules:`): alert name, severity under labels, runbook inside annotations; `alert:` may be any key of the item"""
        items, iind, cur, ann, lab, scal, inrules = [], None, None, None, None, None, False
        for ind, tx in yl(src):
            if tx == "rules:": inrules = True; continue
            if not inrules: continue
            if iind is None:
                if not tx.startswith("- "): continue
                iind = ind
            if ind == iind and tx.startswith("- "):
                cur = {"alert": None, "sev": None, "rb": None}; items.append(cur); ann = lab = scal = None
                tx, ind = tx[2:], iind + 2
            if cur is None: continue
            if scal is not None:
                if ind > scal: continue
                scal = None
            if ann is not None and ind <= ann: ann = None
            if lab is not None and ind <= lab: lab = None
            if ind == iind + 2:
                m = re.fullmatch(r"alert: (\S+)", tx)
                if m: cur["alert"] = m.group(1); continue
                if tx == "annotations:": ann = ind; continue
                if tx == "labels:": lab = ind; continue
                m = re.fullmatch(r"labels: \{(?:[^{}]*, *)?severity: ([a-z]+)(?:, *[^{}]*)?\}", tx)
                if m: cur["sev"] = m.group(1); continue
                if re.fullmatch(r"[A-Za-z_]+: [|>][-+]?", tx): scal = ind; continue
            if lab is not None and ind > lab:
                m = re.fullmatch(r"severity: ([a-z]+)", tx)
                if m: cur["sev"] = m.group(1)
            if ann is not None and ind > ann:
                m = re.fullmatch(r"runbook: ([\"'])(\S+)\1", tx)
                if m: cur["rb"] = m.group(2)
                if re.fullmatch(r"[A-Za-z_]+: [|>][-+]?", tx): scal = ind
        return [x for x in items if x["alert"] is not None]
    for tf in tests:
        if tf.replace(".rules.test.yml", ".rules.yml") not in rules:
            bad.append("%s has no sibling rules file" % tf)
    declared = set()
    for ln in (rd("observability/emitted-metrics.yaml") or "").splitlines():
        m = re.fullmatch(r"- name: (\S+)", ln.strip())
        if m: declared.add(m.group(1))
    used, alerts_all, exprs, sevs, sels = set(), [], {}, {}, {}
    if not rules:
        bad.append("observability/alerts/ has no <name>.rules.yml: this module ships alert rules")
    else:
        lock = {}
        for ln in (rd("observability/image.lock") or "").splitlines():
            m = re.fullmatch(r"\s*(prometheus\.(?:image|tag|digest))\s*=\s*(\S+)\s*", ln)
            if m: lock.setdefault(m.group(1), []).append(m.group(2))
        for k in ("prometheus.image", "prometheus.tag", "prometheus.digest"):
            if len(lock.get(k, [])) != 1: bad.append("observability/image.lock needs exactly one %s line" % k)
        if not re.fullmatch(r"sha256:[0-9a-f]{64}", (lock.get("prometheus.digest") or [""])[0]):
            bad.append("observability/image.lock prometheus.digest is not sha256: + 64 hex")
        if "latest" in lock.get("prometheus.tag", []): bad.append("observability/image.lock prometheus.tag must not be latest")
        runbook = rd("observability/RUNBOOK.md")
        if runbook is None: bad.append("observability/RUNBOOK.md is missing")
        anchors, fence = set(), None  # fence: (char, length) of the open CommonMark fence
        for ln in (runbook or "").splitlines():
            if fence is not None:
                fm = re.fullmatch(r" {0,3}(`{3,}|~{3,})[ \t]*", ln)
                if fm and fm.group(1)[0] == fence[0] and len(fm.group(1)) >= fence[1]: fence = None
                continue
            fm = re.match(r" {0,3}(`{3,}|~{3,})(.*)", ln)
            if fm and not (fm.group(1)[0] == "`" and "`" in fm.group(2)): fence = (fm.group(1)[0], len(fm.group(1))); continue
            m = re.fullmatch(r"## (.+?)\s*", ln)
            if m: anchors.add(re.sub(r" ", "-", re.sub(r"[^a-z0-9 -]", "", m.group(1).lower())))
        for rf in rules:
            tf = rf.replace(".rules.yml", ".rules.test.yml")
            tsrc = rd("observability/alerts/" + tf)
            fired, quiet, undecl = set(), set(), []
            if tsrc is None: bad.append("%s has no sibling %s" % (rf, tf))
            else:
                tl = yl(tsrc)
                entries, inlist = [], False
                for ind, tx in tl:
                    if ind == 0 and tx == "rule_files:": inlist = True; continue
                    if inlist and ind == 0 and not tx.startswith("- "): inlist = False
                    if inlist and tx.startswith("- "): entries.append(tx[2:].strip().strip("\"'"))
                if entries != [rf]: bad.append("%s rule_files must list exactly %s (found %s)" % (tf, rf, entries))
                for nm, fi in test_cases(tl):
                    if fi is None:
                        if nm not in undecl: undecl.append(nm)
                    else: (fired if fi else quiet).add(nm)
                for nm in undecl: bad.append("%s: the alert_rule_test for %s has no exp_alerts: add `exp_alerts: []` (a quiet case) or `exp_alerts:` with the list of expected alerts (a firing case)" % (tf, nm))
            rsrc = rd("observability/alerts/" + rf) or ""
            its = rule_items(rsrc)
            if not its: bad.append("%s holds no alert" % rf)
            parts = re.split(r"(?m)^\s*-\s+alert:\s*", rsrc)[1:]
            body = {}
            for p in parts:
                nm = p.split("\n", 1)[0].strip()
                body[nm] = "\n".join(x for x in p.split("\n")[1:] if not x.lstrip().startswith("#"))
            for it in its:
                name, rb = it["alert"], it["rb"]
                alerts_all.append(name); sevs[name] = it["sev"]
                if rb != "RUNBOOK.md#" + name.lower(): bad.append("alert %s has no runbook annotation RUNBOOK.md#%s (its own anchor) inside its annotations" % (name, name.lower()))
                elif name.lower() not in anchors: bad.append("alert %s has no ## %s heading in RUNBOOK.md" % (name, name))
                if it["sev"] is None: bad.append("alert %s has no severity under its labels" % name)
                if tsrc is not None and name not in undecl and name not in fired: bad.append("alert %s has no firing case (a test with non-empty exp_alerts) in %s" % (name, tf))
                if tsrc is not None and name not in undecl and name not in quiet: bad.append("alert %s has no quiet case (a test with empty exp_alerts) in %s" % (name, tf))
            for nm, b in body.items():
                ex = re.search(r"(?ms)^\s*expr:\s*(.*?)^\s*for:", b)
                exprs[nm] = set(re.findall(r"\bsvc_[a-z0-9_]+", ex.group(1) if ex else ""))
                sels[nm] = set(re.findall(r"\bsvc_[a-z0-9_]+\{[^}]*\}", ex.group(1) if ex else ""))
                for s in exprs[nm]:
                    used.add(s)
                    if s not in declared: bad.append("alert %s selects %s, which emitted-metrics.yaml does not declare" % (nm, s))
    pages = sorted(n for n in sels if sevs.get(n) == "page")
    for i, n1 in enumerate(pages):
        for n2 in pages[i + 1:]:
            for sl in sorted(sels[n1] & sels[n2]):
                bad.append("alerts %s and %s are both page and select the same series %s: one condition would page twice (make one a warning, or give it a distinguishing condition)" % (n1, n2, sl))
    rm = rd("README.md") or ""
    mm = re.search(r"(?ms)^Required metrics[^\n]*\n\n((?:- `[^`]+`\n)+)", rm)
    req = set(re.findall(r"- `([^`]+)`", mm.group(1))) if mm else None
    if req is None: bad.append("README.md has no `Required metrics` list (a bullet list of backticked series)")
    else:
        for s in sorted(req - declared): bad.append("README required metric %s is not declared in emitted-metrics.yaml" % s)
        for s in sorted(used - req): bad.append("the rules select %s, which README's required-metrics list does not name" % s)
        for s in sorted(req - used): bad.append("README lists %s as required but no rule selects it" % s)
    rows = re.findall(r"(?m)^\| (Svc\w+) \| ([^|]+) \| (\w+) \|$", rm)
    if not rows: bad.append("README.md has no alert table (| Alert | Series | Severity |)")
    else:
        names = [r[0] for r in rows]
        for n, cell, sv in rows:
            if n in exprs and set(re.findall(r"`(svc_[a-z0-9_]+)`", cell)) != exprs[n]: bad.append("README alert table: the series of %s differ from the ones its expr selects" % n)
            if n in sevs and sevs[n] != sv: bad.append("README alert table: the severity of %s is %s, the rule says %s" % (n, sv, sevs[n]))
        for a in alerts_all:
            if a not in names: bad.append("README alert table has no row for %s" % a)
        for n in names:
            if n not in alerts_all: bad.append("README alert table names %s, which no rule defines" % n)
    return bad
@rule("alert-rules")
def _():
    ab = _alert_rules()
    if ab:
        fail("alert-rules", "; ".join(ab))


@rule("production-yaml")
def _():
    if not re.search(r"^  language: elixir$", PROD, re.M):
        fail("production-yaml", "service.language is not elixir")
    ids = re.findall(r"^ {2,6}[a-z_]+: ([^\s:][^:]*\.exs)::(.+)$", PROD, re.M)
    if len(ids) < 10:
        fail("production-yaml", "production.yaml cites %d tests, fewer than 10" % len(ids))
    for f, name in ids:
        names = test_names_plain(f)
        if names is None:
            fail("production-yaml", "cited test file test/%s does not exist" % f)
        elif name.strip() not in names:
            fail("production-yaml", "test/%s has no test or property named %r" % (f, name.strip()))
    for g in ("cheap", "presubmit"):
        m = re.search(r'^  %s: "make ([a-z-]+)"$' % g, PROD, re.M)
        if not m or m.group(1) not in RULESET:
            fail("production-yaml", "gates.%s is not a make target of this unit" % g)
    for k in ("verified:", "implemented:", "driven:", "out_of_scope:", "gates:"):
        if k not in PROD:
            fail("production-yaml", "production.yaml lacks the %s section" % k)
    for m in re.finditer(r"^  [a-z_]+: ((?:lib|mix)[^\s#]*)#?[A-Za-z_]*", PROD, re.M):
        f = m.group(1).split("#")[0]
        if not isreg(os.path.join(d, f)):
            fail("production-yaml", "driven path %s does not exist" % f)


TEST_BAN = [r"System\.(?:halt|stop|cmd|shell)\b", r":erlang\.halt", r":init\.(?:stop|halt)", r"@tag\s+:skip", r"@tag\s+skip:", r"@moduletag\s+:?skip",
            r"@describetag\s+:?skip", r"ExUnit\.configure", r"System\.at_exit", r"Code\.(?:eval|compile)_file", r"\bMix\.install\b", r"@tag\s+:?(?:pending|todo)\b"]


@rule("test-sources")
def _():
    for p in ex_files("test"):
        t = rd(p) or ""
        code = strip_ex(t)
        for pat in TEST_BAN:
            m = re.search(pat, code)
            if m:
                fail("test-sources", "%s:%d uses %s: a test may not stop the VM, skip itself, reconfigure the runner or shell out" % (p, code[:m.start()].count("\n") + 1, m.group(0)))
        for m in re.finditer(r'^\s*(?:test|property)\s+"[^"]*"\s*$', t, re.M):
            fail("test-sources", "%s:%d is a test with no body (pending, the runner skips it)" % (p, t[:m.start()].count("\n") + 1))
        if p.endswith("_test.exs") and "use ExUnit.Case" not in code:
            fail("test-sources", "%s is a test file that does not `use ExUnit.Case`" % p)
    th = strip_ex(rd("test/test_helper.exs") or "")
    if not re.search(r"ExUnit\.start\(\s*exclude: \[\]", th):
        fail("test-sources", "test_helper.exs must start ExUnit with exclude: [] (no excluded tag)")
    if re.search(r"\binclude:|\bonly:|\bmax_failures", th):
        fail("test-sources", "test_helper.exs narrows the run (include, only, max_failures)")


@rule("workflow-paths")
def _():
    if not WF:
        fail("workflow-paths", "the workflow is missing"); return
    if re.search(r"^\s*schedule:|\bcron:", WF, re.M):
        fail("workflow-paths", "the workflow defines a schedule")
    if re.search(r"pull_request_target|secrets\.", WF):
        fail("workflow-paths", "the workflow uses pull_request_target or a secret")
    if not re.search(r"^permissions:\n  contents: read$", WF, re.M):
        fail("workflow-paths", "the workflow token is not `permissions: contents: read`")
    for u in re.findall(r"uses:\s*(\S+)", WF):
        if not re.fullmatch(r"[\w./-]+@[0-9a-f]{40}", u):
            fail("workflow-paths", "action %s is not pinned to a 40-hex commit" % u)
    sets = {}
    for trig in ("pull_request", "push"):
        m = re.search(r"^  %s:\n(?:    branches:[^\n]*\n)?    paths:\n((?:      - \"[^\"]+\"\n)+)" % trig, WF, re.M)
        sets[trig] = re.findall(r'"([^"]+)"', m.group(1)) if m else None
        if sets[trig] is None:
            fail("workflow-paths", "the %s trigger has no paths filter (an unrelated change would run it)" % trig)
    if None not in sets.values() and sorted(sets["pull_request"]) != sorted(sets["push"]):
        fail("workflow-paths", "the pull_request and push path filters differ")
    cover = ["mix.exs", "mix.lock", ".formatter.exs", "Makefile", "unit.mk", "Dockerfile", "image.lock", "production.yaml", ".dockerignore", ".editorconfig",
             ".gitignore", "lib/**", "test/**", "gates/**", "observability/**", "security/**", ".github/workflows/elixir-unit.yml"]
    for trig, ps in sets.items():
        for c in cover:
            if ps is not None and c not in ps:
                fail("workflow-paths", "the %s path filter does not cover %s" % (trig, c))
    wf_code = "\n".join(x for x in WF.splitlines() if not x.lstrip().startswith("#"))
    for c in ("make deps", "make verify"):
        if not re.search(r"^\s+(?:- )?run: %s$" % re.escape(c), wf_code, re.M):
            fail("workflow-paths", "the workflow never runs `%s`" % c)
    jm = re.search(r"^jobs:\n((?:(?:  .*)?\n)*)", WF, re.M)
    jobs = re.findall(r"^  ([A-Za-z0-9_-]+):\s*$", jm.group(1), re.M) if jm else []
    if "make check-fast" in wf_code or len(jobs) != 1:
        fail("workflow-paths", "the workflow must be ONE job running `make verify` (which includes check-fast), not a second cold runner")
    mt = re.search(r"^    timeout-minutes: (\d+)$", WF, re.M)
    if not mt or int(mt.group(1)) > 15:
        fail("workflow-paths", "the job has no timeout-minutes, or one above 15")
    cm = re.search(r"uses: actions/cache@[0-9a-f]{40}[^\n]*\n        with:\n          path: \|\n((?:            [^\n]+\n)+)          key: ([^\n]+)\n", WF)
    if not cm:
        fail("workflow-paths", "the workflow has no actions/cache step with a path list and a key")
    else:
        for need in (".mix-home", "deps", "_build"):
            if not re.search(r"/%s$" % re.escape(need), cm.group(1), re.M):
                fail("workflow-paths", "the cache does not hold %s" % need)
        for need in ("mix.exs", "mix.lock", "image.lock"):
            if need not in cm.group(2):
                fail("workflow-paths", "the cache key does not hash %s" % need)
    if "workflow_call" not in WF or not re.search(r"workflow_call:\n    inputs:\n      working-directory:\n", WF):
        fail("workflow-paths", "the workflow cannot be called with a working-directory")


@rule("gate-copy")
def _():
    mod = os.path.join(here, "scripts", "service-elixir-check.sh")
    cp = os.path.join(d, "gates", "unit-check.sh")
    if isreg(mod) and isreg(cp) and os.path.realpath(mod) != os.path.realpath(cp):
        if open(mod, "rb").read() != open(cp, "rb").read():
            fail("gate-copy", "gates/unit-check.sh differs from scripts/service-elixir-check.sh")
    if isreg(cp) and not os.access(cp, os.X_OK):
        fail("gate-copy", "gates/unit-check.sh is not executable")


@rule("service-name")
def _():
    m = re.search(r"^service:\n  name: (\S+)$", PROD, re.M)
    if not m or not re.fullmatch(r"<SERVICE>|[a-z][a-z0-9-]{0,39}", m.group(1)):
        fail("service-name", "production.yaml service.name is not the <SERVICE> slot or lower kebab-case")
    if not re.search(r"app:\s*:service\b", MIXC):
        fail("service-name", "mix.exs app is not :service (the zones are named Service.*)")


@rule("manifest")
def _():
    if not manifest:
        return
    mp = os.path.join(here, "module.json")
    if not isreg(mp):
        fail("manifest", "module.json is missing"); return
    m = json.load(open(mp))
    if m.get("id") != os.path.basename(here):
        fail("manifest", "module.json id %r is not the directory name" % m.get("id"))
    if (m.get("unit") or {}).get("language") != "elixir":
        fail("manifest", "module.json unit.language is not elixir")
    placement = m.get("placement", {})
    for p in ALL:
        if p.endswith("/"):
            continue
        if not any(fnmatch.fnmatchcase(p, g) or (g.endswith("/**") and p.startswith(g[:-2])) for g in placement):
            fail("manifest", "template file %s matches no placement glob" % p)
    for g, z in placement.items():
        if z not in ("unit", "root"):
            fail("manifest", "placement %s has zone %r" % (g, z))
    for ex in ("**/_build/**", "**/deps/**", "**/.mix-home/**"):
        if ex not in m.get("exclude", []):
            fail("manifest", "module.json does not exclude %s" % ex)


@rule("self-count")
def _():
    for r in RULES:
        if r != "self-count" and r not in RAN_END:
            fail("self-count", "rule %s did not run to its end" % r)


if only == "self-count":
    pass
fails_out = list(fails)
for line in fails_out:
    print(line)
print("service-elixir-check: ok" if not fails_out else "service-elixir-check: FAIL %d" % len(fails_out))
sys.exit(0 if not fails_out else 1)
PYEOF
