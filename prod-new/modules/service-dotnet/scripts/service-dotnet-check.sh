#!/usr/bin/env bash
# service-dotnet-check.sh [--manifest] [--only RULE] [unit-dir]: hermetic static check of the .NET service
# template (bash + python3 stdlib, no SDK, no docker, no network, about a second). Default dir: the module's
# template/, or the unit itself when shipped as gates/unit-check.sh. Prints `FAIL <rule>: <why>` per violation
# and `service-dotnet-check: ok|FAIL n`.
#
# DESIGN: a CLOSED WORLD. Infrastructure nobody edits in a feature change (Makefile, Dockerfile, workflow, gates,
# props, configs) is pinned by sha256; what developers edit daily (projects, package versions, locks, sources) is
# parsed against allowlists; every other file of the unit, a skipped directory holding a tracked file, an unreadable
# file or a convention file above the unit is a FAILURE. Nothing is "denied by pattern".
#
# RULES (closed world: every tracked file is pinned, parsed, or in a named class; anything else FAILS)
#   pins             sha256 per infrastructure file (Makefile, unit.mk, Dockerfile, gates, workflow, props, configs, ...);
#                    `make repin` rewrites the table and prints the diff. gates/unit-check.sh cannot hold its own hash.
#   closed-world     every file of the unit is pinned, parsed (csproj, lock, source under src/Svc.*/ or tests/Svc.Tests/,
#                    observability and registries yaml, docs/*.md, README, production.yaml) or FAILS naming the file
#   readable         a file that does not decode as UTF-8 (UTF-16 sources!), has a NUL, is a symlink (file or directory)
#                    or a special file FAILS: it is never treated as empty
#   build-output     ANY tracked file under bin/ obj/ .cache/ TestResults/ StrykerOutput/ FAILS (git work tree: tracked
#                    files; otherwise one summarised finding)
#   ancestors        monorepo layout: build/package/lint convention files in the directories ABOVE the unit up to the
#                    repository root FAIL naming the file (the unit ships stoppers for props/targets/editorconfig/tools)
#   files            the discovered MSBuild-relevant file set == the pinned set (nested props, .rsp, csproj ... fail)
#   central-packages Directory.Packages.props: exact PackageVersion entries only, no Condition
#   project-props    EVERY csproj: element/property/item/attribute allowlists, Include split on `;`, no wildcards,
#                    FrameworkReference only in the shell (and AspNetCore in the test project)
#   zones            zone graph from ALL references; InternalsVisibleTo for the tests only; a boundary test exists
#   zone-sources     core / orchestration sources (comments and strings stripped, interpolation holes KEPT)
#   suppressions     #pragma / SuppressMessage / #nullable / directives; generated-code escapes (Roslyn's heuristics)
#   test-types       no type declared in a test project is named like a test-framework, base-library or unit type (a class
#                    FactAttribute would shadow [Fact]); no `Skip` in any test file; no custom Fact/Theory/Data attribute
#   test-sources     test sources are an ALLOWLIST: allowed usings and qualified names (not Xunit.Sdk/Abstractions/v3), no [assembly:]/
#                    [module:], no static constructor, base types from a short list, no process/environment/dynamic/threads, no
#                    file or reflection access except in the two pinned boundary/observability test files, no process/temp/gate
#                    path literal, no runner/props/targets files under tests/
#   spelling         no backslash, `@` or non-ASCII character outside string/char literals and comments (unicode-escaped or verbatim
#                    identifiers would hide a name from every text rule); test projects: <Using> items and `global using` held to the using allowlist
#   workflow-base-check  the workflow runs the BASE ref's copy of gates/base-check.sh (the head copy only as the fallback)
#   workflow-schedule  the workflow defines no `schedule:` or `cron:` trigger (no scheduled workflows: the audit runs in `make verify` on every pull request and push)
#   results          (--trx FILE) the verdict: the TRX report lists exactly the test methods the sources declare, every one
#                    passed, none skipped, counters consistent (the test process cannot be trusted to say so itself)
#   origins          image.lock repositories and the package source equal the ORIGINS table, which a repin never rewrites
#   env-one-place    environment and configuration access in exactly ONE file
#   lock-files       a lock per project, consistent with the central versions
#   config-keys      README config keys == ServiceConfig.Keys
#   observability    metric/span manifests == src names, both directions; endpoints; log methods
#   alert-rules      (only when observability/alerts/*.rules.yml exists) sibling test whose rule_files lists exactly its rules file, observability/image.lock
#                    with prometheus.image/tag/digest (one each, sha256 + 64 hex, tag not latest), RUNBOOK.md with a ## heading per alert (outside
#                    code fences) matching the alert's own annotations runbook, a severity under the alert's own labels, a firing case (non-empty
#                    exp_alerts) AND a quiet case (exp_alerts: []) per alert; the cases themselves are run by promtool (scripts/module-rules-test.sh, CI)
#   production-yaml  every cited test exists, is a public [Fact]/[Theory] (data for a theory) with no Skip/Explicit, in a public
#                    non-abstract class (nesting included); every test file has a verifies header
#   container-cleanup every gates/*.sh that runs `docker run` has a --cidfile in a private mktemp dir that no -v mounts, removes the container
#                    by the validated 64-hex id (never by name) on EXIT, INT and TERM, and `rm -rf`s only its own mktemp path
#   gitignore        build output and caches are ignored
#   secrets          no secret-looking material in the tree
#   manifest         (--manifest) module.json and the byte copy gates/unit-check.sh
#
# WHAT A TOKEN-LEVEL SOURCE CHECK CANNOT CATCH (stated, not hidden): code reached through interpolation holes
# ($"{...}") is blanked with the string; reflection through a string built at run time; a banned API called via a
# local alias of a type this check does not name; semantics (a rule written correctly but wrong). The compiler,
# BannedApiAnalyzers, the boundary test and the mutation threshold are the second line for those.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
manifest=0; only=""; dir=""; repin=0; trx=""; console=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --manifest) manifest=1; shift ;;
    --repin) repin=1; shift ;;
    --console) [ "$#" -ge 2 ] || { echo "usage: service-dotnet-check.sh --console FILE" >&2; exit 2; }; console="$2"; shift 2 ;;
    --trx) [ "$#" -ge 2 ] || { echo "usage: service-dotnet-check.sh --trx FILE" >&2; exit 2; }; trx="$2"; shift 2 ;;
    --only) [ "$#" -ge 2 ] || { echo "usage: service-dotnet-check.sh [--manifest] [--only RULE] [unit-dir]" >&2; exit 2; }; only="$2"; shift 2 ;;
    -*) echo "usage: service-dotnet-check.sh [--manifest] [--only RULE] [unit-dir]" >&2; exit 2 ;;
    *) dir="$1"; shift ;;
  esac
done
if [ -z "$dir" ]; then if [ -d "$here/template" ]; then dir="$here/template"; else dir="$here"; fi; fi
exec python3 -I -B - "$dir" "$here" "$manifest" "$only" "${BASH_SOURCE[0]}" "$repin" "$trx" "$console" <<'PYCHECK'
import fnmatch, json, os, posixpath, re, shlex, sys, xml.etree.ElementTree as ET

D, HERE, MANIFEST, ONLY, SELF = sys.argv[1], sys.argv[2], sys.argv[3] == "1", sys.argv[4], sys.argv[5]
REPIN = sys.argv[6] == "1"
TRX = sys.argv[7]
CONSOLE = sys.argv[8]
SLOT = "<" + "SERVICE" + ">"  # never written literally: the assembler substitutes it inside this file too
import hashlib, subprocess
FAILS = []
RULES = {}
BUILD_DIRS = {"bin", "obj", ".cache", "TestResults", "StrykerOutput"}  # skipped while walking AND must hold no tracked file
SKIP_DIRS = BUILD_DIRS | {".git"}

def rule(name):
    def deco(f):
        RULES[name] = f
        return f
    return deco

def fail(r, why):
    FAILS.append("FAIL %s: %s" % (r, why))

def rd(rel, r=None):
    try:
        with open(os.path.join(D, rel), encoding="utf-8") as fh:
            return fh.read()
    except (OSError, UnicodeDecodeError):
        if r:
            fail(r, "missing or unreadable %s" % rel)
        return None

def walk_all():
    out = []
    for root, dirs, files in os.walk(D):
        dirs[:] = sorted(x for x in dirs if x not in SKIP_DIRS)
        out += [os.path.relpath(os.path.join(root, f), D).replace(os.sep, "/") for f in sorted(files)]
    return out

def walk(sub, ext):
    return [f for f in walk_all() if f.startswith(sub.rstrip("/") + "/") and f.endswith(ext)]

def xml(rel, r):
    t = rd(rel, r)
    if t is None:
        return None
    if "<!DOCTYPE" in t or "<!ENTITY" in t:
        fail(r, "%s declares a DOCTYPE or entity (refused: entity expansion)" % rel)
        return None
    try:
        return ET.fromstring(t)
    except ET.ParseError as e:
        fail(r, "%s is not well-formed XML: %s" % (rel, e))
        return None

def js(rel, r):
    t = rd(rel, r)
    if t is None:
        return None
    def h(pairs):
        ks = [k for k, _ in pairs]
        if len(ks) != len(set(ks)):
            raise ValueError("duplicate key")
        return dict(pairs)
    try:
        return json.loads(t, object_pairs_hook=h)
    except ValueError as e:
        fail(r, "%s is not valid JSON: %s" % (rel, e))
        return None

EXACT = re.compile(r"\d+\.\d+\.\d+")
CSPROJ = ["src/Svc.Core/Svc.Core.csproj", "src/Svc.Orchestration/Svc.Orchestration.csproj",
          "src/Svc.Shell/Svc.Shell.csproj", "tests/Svc.Tests/Svc.Tests.csproj"]
LOCKS = [os.path.dirname(c) + "/packages.lock.json" for c in CSPROJ]
# The pinned set of build-affecting files and the role (= the rule that owns its content).
PINNED = {"Directory.Packages.props": "central-packages", "Svc.slnx": "zones"}
PINNED.update({c: "project-props" for c in CSPROJ})
PINNED.update({l: "lock-files" for l in LOCKS})
# INFRASTRUCTURE nobody has a reason to edit in a feature change is pinned by CONTENT (sha256, see the pins rule),
# not parsed: a parser can be walked around one construct at a time, a hash cannot. The table is rewritten by
# `make repin` (--repin), which prints every changed pin. gates/unit-check.sh itself cannot hold its own hash.
PIN_FILES = ["Directory.Build.targets", "Makefile", "unit.mk", "Dockerfile", ".dockerignore", ".editorconfig", "tests/.editorconfig", "nuget.config", "global.json",
             "Directory.Build.props", "BannedSymbols.txt", "image.lock", ".config/dotnet-tools.json", "tests/Svc.Tests/stryker-core.json",
             "tests/Svc.Tests/stryker-orchestration.json", "gates/in-dotnet.sh", "gates/audit.sh", "gates/canary.sh", "gates/base-check.sh", ".github/workflows/dotnet-unit.yml",
             "tests/Svc.Tests/Architecture/BoundaryTests.cs", "tests/Svc.Tests/Http/ObservabilityContractTests.cs",
             "tests/BannedSymbols.Tests.txt", "tests/Svc.Tests/Support/UnitFiles.cs"]
# Files whose template content carries the service-name slot: the digest is taken with the service name put back to
# the slot token (normalised EXACTLY that, nothing wider). None of the pinned files carries it today.
PIN_SLOTTED = set()
INFRA_DIRS = {"gates": {"in-dotnet.sh", "audit.sh", "canary.sh", "base-check.sh", "unit-check.sh"}}  # other workflows may exist beside ours
# BEGIN PINS
PINS = {
    "Directory.Build.targets": "366a2a40be95a7133dfbad82c8372605a1249fef2d7a25bbec27effe9b508176",
    "Makefile": "5d3b4a431ebb9b0b81e424d7ca92dc477f71343885c379697abcd0e32564d73a",
    "unit.mk": "472311a9c290172841cba7dd86391aeabcd26ba8e8a431f4ae5e96c064ea2bf7",
    "Dockerfile": "bd7579a7b7037adb8aebc2468e413e121a7aef4a9f543b092018a80bfd197e73",
    ".dockerignore": "29ba4faa0f883946d25f5fa52eb54c80dfc494862258c0aa16a7e1285b2eee93",
    ".editorconfig": "763e6b8c9bdc51b82cc7290401551cfb17c11389e95d267f86ec7d568ba99778",
    "tests/.editorconfig": "29bbb9f58b1f03bff77aa268f0f3b4f97cac857e737efad776e43fddac218d54",
    "nuget.config": "cb93c65e28718aa9075fce221e9f9cea9e72d3fe1b30462383448a591f5b3aa1",
    "global.json": "1611fd8a78391a91ae11893b73f5eb4ab1ba64787a6d492d025a2ca5767de380",
    "Directory.Build.props": "89746b1c63c1968af9e5a8c68728b88050685871da231f76394855b9d1e095f5",
    "BannedSymbols.txt": "5f79954cde2c8d0e45f0609aa7104fb5f0b73d4a2f757c3142f1710d5197d7a3",
    "image.lock": "cef87df7a95a470d8e6ee0109548c2c5bc994341a12a407e2c025cba68b02194",
    ".config/dotnet-tools.json": "8fdaae41f6a50eb3df9ce205782b1498120061aee6a5854cd05d3c1a7923725f",
    "tests/Svc.Tests/stryker-core.json": "f40d20ab8d919372cad14408b01e9be36cfa2da15c3b996bd2d4b5c10dbc0fdb",
    "tests/Svc.Tests/stryker-orchestration.json": "d4e101025e32c1e5009460442d4661916b40e7074310e67a7f05ad5a1c0ec7c0",
    "gates/in-dotnet.sh": "e542abd845bab2acd8cb271c2b1c80618952a6cde31b1d147613af620160671b",
    "gates/audit.sh": "810ff940b3d4b3d606925c0c9ab8e4da28d0b25e63e8dd66ed53167299376fd7",
    "gates/canary.sh": "65cd5d0b62ac64430415c6612eb5920a6ae82a408f8ef0718a5e55484156e9af",
    "gates/base-check.sh": "e03a7f5c12ff854b91cf5eb3a0ce85be74202ab78976c16d5720acab938aff51",
    ".github/workflows/dotnet-unit.yml": "8612b9cde4f93fbb71d200e2f2da12ca099a4ab1b356788a95985d7ab37c02f1",
    "tests/Svc.Tests/Architecture/BoundaryTests.cs": "740d37af962a67c4da0f3ca8bfc815fb66041b8c4e2d69c192e31f25201d737a",
    "tests/Svc.Tests/Http/ObservabilityContractTests.cs": "6ff9aa8b20688fcdda70ab4fb439c2a885e8127a8544eda82c3c9a26c211e8a5",
    "tests/BannedSymbols.Tests.txt": "59d95fc7aeda9df2a0bbb39c9215f6790f69a2aad4a83d8d0b43a349987754ef",
    "tests/Svc.Tests/Support/UnitFiles.cs": "651ef1402f8fe38b35e74c0ecd4ec5c089f6b2ce7f5f0ec6198c9ab9f80510eb",
}
# END PINS
# ORIGINS: where the unit's toolchain and packages come from. `make repin` NEVER rewrites this block, and gates/base-check.sh
# refuses any change to this script outside the pin table, so an origin moves only through a reviewed change of the module.
# BEGIN ORIGINS
ORIGINS = {
    "nuget_source": "https://api.nuget.org/v3/index.json",
    "sdk_image_repo": "mcr.microsoft.com/dotnet/sdk",
    "runtime_image_repo": "mcr.microsoft.com/dotnet/aspnet",
}
# END ORIGINS
# Files that are not MSBuild inputs but must exist.
OTHER_REQUIRED = ["README.md", ".gitignore", "production.yaml", "gates/unit-check.sh", "observability/spans.yaml", "observability/emitted-metrics.yaml",
    "src/Svc.Shell/Platform/ServiceConfig.cs"] + PIN_FILES
MSBUILD_NAME = re.compile(r"(?i)(\.[a-z]*proj$|\.(props|targets|rsp|ruleset|globalconfig|slnx?|projitems|shproj|nuspec|sln)$|^directory\.(build|packages)\.|^nuget\.config$|^global\.json$|^\.editorconfig$|^\.globalconfig$|^stryker.*\.json$|^dotnet-tools\.json$|^packages\.lock\.json$|^bannedsymbols.*\.txt$|^msbuild.*\.rsp$)")

def locate(f):
    """The workflow lives at the repository root: in the monorepo layout that is two levels above the unit."""
    p = os.path.join(D, f)
    if not os.path.exists(p) and f.startswith(".github/") and os.path.basename(os.path.dirname(os.path.abspath(D))) == "services":
        q = os.path.join(D, "..", "..", f)
        if os.path.exists(q):
            return q
    return p

def service_name():
    m = re.search(r"^  name: (\S+)$", rd("production.yaml") or "", re.M)
    return m.group(1) if m else None

def pin_digest(data, slotted, name):
    """sha256 of the file bytes; for a slot-bearing file the service name is first put back to the slot token."""
    if slotted and name and name != SLOT:
        data = data.replace(name.encode(), SLOT.encode())
    return hashlib.sha256(data).hexdigest()

def current_pins():
    out, name = {}, service_name()
    for f in PIN_FILES:
        try:
            with open(locate(f), "rb") as fh:
                out[f] = pin_digest(fh.read(), f in PIN_SLOTTED, name)
        except OSError:
            out[f] = None
    return out

@rule("pins")
def _():
    cur = current_pins()
    for f in PIN_FILES:
        if cur[f] is None:
            fail("pins", "%s is pinned infrastructure and is missing" % f)
        elif PINS.get(f) != cur[f]:
            fail("pins", "%s is pinned infrastructure: change it in the template and update its pin in the same change (make repin)" % f)
    for f in sorted(set(PINS) - set(PIN_FILES)):
        fail("pins", "the pin table names %s, which is not a pinned file" % f)
    for d, allowed in INFRA_DIRS.items():
        base = os.path.join(D, d)
        listed = []
        for root, _dirs, fs in os.walk(base):
            listed += [os.path.relpath(os.path.join(root, x), base).replace(os.sep, "/") for x in fs]
        for rel in sorted(listed):
            f = d + "/" + rel
            if rel not in allowed:
                fail("pins", "%s is inside pinned infrastructure (%s/) but is not one of its files: %s" % (f, d, sorted(allowed)))

@rule("build-output")
def _():
    """MSBuild auto-imports obj/<project>.*.props|targets, a .cs under TestResults/ is compiled, .cache/ holds the user-level
    NuGet config and the trusted packages folder: ANY tracked file under a directory the walk skips is an escape."""
    inside = subprocess.run(["git", "-C", D, "rev-parse", "--is-inside-work-tree"], capture_output=True, text=True).stdout.strip() == "true"
    files = []
    if inside:
        tracked = subprocess.run(["git", "-C", D, "ls-files", "-z", "--", "."], capture_output=True, text=True).stdout.split("\0")
        files = [f for f in tracked if f]
    else:
        for root, dirs, fs in os.walk(D):
            dirs[:] = [x for x in dirs if x != ".git"]
            files += [os.path.relpath(os.path.join(root, f), D).replace(os.sep, "/") for f in fs]
    bad = sorted(f for f in files if BUILD_DIRS & set(f.split("/")[:-1]))
    if inside:
        for f in bad:
            fail("build-output", "%s is a TRACKED file under %s/ (build output, caches and tool output must hold no tracked file): remove it" % (f, "/".join(sorted(BUILD_DIRS & set(f.split("/")[:-1])))))
    elif bad:
        fail("build-output", "%d file(s) under bin/ obj/ .cache/ TestResults/ StrykerOutput/ (first: %s) in a tree that is not a git work tree: clean the build output or check from a git checkout" % (len(bad), bad[0]))

ANCESTOR_RE = re.compile(r"(?i)^(directory\.(build|packages|solution)\.[a-z]+|nuget\.config|global\.json|\.editorconfig|\.globalconfig|msbuild\.rsp)$")

def ancestor_dirs():
    d = os.path.abspath(D)
    if d == os.path.join(os.path.abspath(HERE), "template") or os.path.isdir(os.path.join(d, ".git")):
        return []  # the module's own template, or the repository root itself
    chain, cur = [], os.path.dirname(d)
    while cur != os.path.dirname(cur):
        chain.append(cur)
        if os.path.isdir(os.path.join(cur, ".git")):  # a .git FILE (submodule, linked worktree): keep walking to the superproject
            return chain
        cur = os.path.dirname(cur)
    return chain[:2] if os.path.basename(os.path.dirname(d)) == "services" else []

def editorconfig_is_inert_root(path):
    # tolerated only when the file's FIRST directive is `root = true` (EditorConfig: it cannot reach a file the unit's own root = true copy shadows
    # anyway); any other content, an unreadable file or a file that is not a regular file stays RED
    try:
        if os.path.islink(path) or not os.path.isfile(path):
            return False
        with open(path, encoding="utf-8-sig") as f:  # a UTF-8 BOM before `root = true` is tolerated (EditorConfig readers skip it)
            for line in f:
                t = line.strip()
                if not t or t[0] in "#;":
                    continue
                return re.fullmatch(r"root\s*=\s*true", t, re.I) is not None
    except (OSError, UnicodeDecodeError):
        return False
    return False

@rule("ancestors")
def _():
    for a in ancestor_dirs():
        for n in sorted(os.listdir(a)):
            if ANCESTOR_RE.match(n) or n.lower() == "directory.build.rsp":
                if n == ".editorconfig" and editorconfig_is_inert_root(os.path.join(a, n)):
                    continue  # a monorepo root's own `root = true` file (monorepo-root ships one): the unit's own root = true copy stops the walk before it
                fail("ancestors", "%s is a build/package/lint convention file above the unit: MSBuild, NuGet or the SDK reads it (the unit's own copy only stops the walk for props, targets, .editorconfig and tool manifests): remove it" % os.path.join(a, n))
        if os.path.isfile(os.path.join(a, ".config", "dotnet-tools.json")):
            fail("ancestors", "%s is a tool manifest above the unit: remove it" % os.path.join(a, ".config", "dotnet-tools.json"))

def entries():
    """Every directory entry of the unit outside the build-output directories (those are build-output's business)."""
    out = []
    for root, dirs, fs in os.walk(D):
        for x in list(dirs):
            if os.path.islink(os.path.join(root, x)):
                out.append((os.path.relpath(os.path.join(root, x), D).replace(os.sep, "/"), "dir"))
        dirs[:] = sorted(x for x in dirs if x not in SKIP_DIRS and not os.path.islink(os.path.join(root, x)))
        for f in sorted(fs):
            out.append((os.path.relpath(os.path.join(root, f), D).replace(os.sep, "/"), "file"))
    return out

@rule("readable")
def _():
    import stat
    for rel, kind in entries():
        pth = os.path.join(D, rel)
        if os.path.islink(pth):
            fail("readable", "%s is a symbolic link (the build and the check could read different files): remove it" % rel); continue
        if kind == "dir" or not stat.S_ISREG(os.lstat(pth).st_mode):
            fail("readable", "%s is not a regular file" % rel); continue
        data = open(pth, "rb").read()
        try:
            data.decode("utf-8-sig")
        except UnicodeDecodeError:
            fail("readable", "%s does not decode as UTF-8 (UTF-16/UTF-32 or another encoding): the check would read it as empty while the compiler reads it. Re-save it as UTF-8" % rel); continue
        if b"\0" in data:
            fail("readable", "%s contains a NUL byte" % rel)

CLASSES = [re.compile(p) for p in (r"src/Svc\.(Core|Orchestration|Shell)/.+\.cs", r"tests/Svc\.Tests/.+\.cs", r"docs/.+\.md",
    r"registries/[a-z-]+\.yaml", r"observability/[a-z-]+\.yaml",
    r"observability/alerts/[a-z-]+\.rules(\.test)?\.yml", r"observability/image\.lock", r"observability/RUNBOOK\.md")]

@rule("closed-world")
def _():
    known = set(PINNED) | set(PIN_FILES) | set(OTHER_REQUIRED)
    for rel, kind in entries():
        if kind == "file" and rel not in known and not any(c.fullmatch(rel) for c in CLASSES):
            fail("closed-world", "%s is neither pinned, parsed nor in an allowlisted class (sources under src/Svc.*/ and tests/Svc.Tests/, docs/*.md, registries/ and observability/ yaml): remove it or extend the check first" % rel)

@rule("files")
def _():
    found = {f for f in walk_all() if MSBUILD_NAME.search(posixpath.basename(f)) or f.startswith(".config/")}
    for f in sorted(found - set(PINNED) - set(PIN_FILES)):
        fail("files", "%s is outside the pinned build-file set (a nested/new MSBuild, editorconfig, props, targets, rsp, csproj or tool file must extend the pinned list and its rules first)" % f)
    for f in sorted(set(PINNED) - found):
        fail("files", "missing %s" % f)
    for f in OTHER_REQUIRED:
        if not os.path.isfile(locate(f)):
            fail("files", "missing %s" % f)

def no_condition(root, rel, r):
    for e in root.iter():
        if any(k.lower() == "condition" for k in e.attrib):
            fail(r, "%s: element %s carries a Condition" % (rel, e.tag))

CENTRAL_PROPS = {"ManagePackageVersionsCentrally", "CentralPackageTransitivePinningEnabled"}

@rule("central-packages")
def _():
    root = xml("Directory.Packages.props", "central-packages")
    if root is None:
        return
    no_condition(root, "Directory.Packages.props", "central-packages")
    if root.tag != "Project" or root.attrib or [c.tag for c in root if c.tag not in ("PropertyGroup", "ItemGroup")]:
        fail("central-packages", "Directory.Packages.props: only a bare Project with PropertyGroup and ItemGroup children is allowed (no Import/Target)")
    pg = {c.tag: (c.text or "").strip() for g in root.findall("PropertyGroup") for c in g}
    for k in CENTRAL_PROPS:
        if pg.get(k) != "true":
            fail("central-packages", "%s is not true" % k)
    if set(pg) - CENTRAL_PROPS:
        fail("central-packages", "unexpected property %s" % sorted(set(pg) - CENTRAL_PROPS))
    vs = [e for g in root.findall("ItemGroup") for e in g]
    if len(vs) < 6:
        fail("central-packages", "only %d package versions (an unparsed list proves nothing)" % len(vs))
    names = [e.get("Include") for e in vs]
    if len(names) != len(set(names)):
        fail("central-packages", "a package is versioned twice")
    for e in vs:
        if e.tag != "PackageVersion" or set(e.attrib) != {"Include", "Version"} or not EXACT.fullmatch(e.get("Version", "")):
            fail("central-packages", "%s is not an exact PackageVersion (no ranges, wildcards, prerelease, conditions)" % e.get("Include"))

ANALYZERS = ["Meziantou.Analyzer", "Microsoft.CodeAnalysis.BannedApiAnalyzers"]

PROPS_OK = {"OutputType": {"Exe", "Library"}, "InvariantGlobalization": {"true"}, "UseAppHost": {"false"}, "IsPackable": {"false"}, "IsTestProject": {"true"}}
ITEM_ATTRS = {"ProjectReference": {"Include"}, "PackageReference": {"Include"}, "FrameworkReference": {"Include"}, "Using": {"Include"},
              "InternalsVisibleTo": {"Include"}, "Content": {"Include", "Link", "CopyToOutputDirectory"}}
SDKS = {"Microsoft.NET.Sdk", "Microsoft.NET.Sdk.Web"}
GRAPH = {"src/Svc.Core/Svc.Core.csproj": set(),
         "src/Svc.Orchestration/Svc.Orchestration.csproj": {"src/Svc.Core/Svc.Core.csproj"},
         "src/Svc.Shell/Svc.Shell.csproj": {"src/Svc.Core/Svc.Core.csproj", "src/Svc.Orchestration/Svc.Orchestration.csproj"},
         "tests/Svc.Tests/Svc.Tests.csproj": {"src/Svc.Core/Svc.Core.csproj", "src/Svc.Orchestration/Svc.Orchestration.csproj", "src/Svc.Shell/Svc.Shell.csproj"}}
CONTENT_PIN = {"Include": "../../observability/*.yaml", "Link": "observability/%(Filename)%(Extension)", "CopyToOutputDirectory": "PreserveNewest"}

def csprojs():
    return [f for f in walk_all() if re.search(r"(?i)\.[a-z]*proj$", f)]

def include_tokens(e):
    return [t.strip() for t in (e.get("Include") or "").split(";")]

def resolve(rel, token):
    return posixpath.normpath(posixpath.join(posixpath.dirname(rel), token.replace("\\", "/")))

def unit_namespaces():
    out = set()
    for f in walk("src", ".cs"):
        out |= set(re.findall(r"\bnamespace\s+([A-Za-z_][\w.]*)\s*[;{]", strip_cs(rd(f) or "")))
    return {n for n in out if n == "Svc" or n.startswith("Svc.")}

@rule("project-props")
def _():
    for rel in csprojs():
        root = xml(rel, "project-props")
        if root is None:
            continue
        no_condition(root, rel, "project-props")
        if root.tag != "Project" or set(root.attrib) != {"Sdk"} or root.get("Sdk") not in SDKS:
            fail("project-props", "%s must be <Project Sdk=Microsoft.NET.Sdk[.Web]> with no other attribute" % rel)
        if rel.endswith("Svc.Shell.csproj") != (root.get("Sdk") == "Microsoft.NET.Sdk.Web"):
            fail("project-props", "%s has the wrong SDK for its zone" % rel)
        for c in root:
            if c.tag == "PropertyGroup" and not c.attrib:
                for p in c:
                    if p.tag not in PROPS_OK or p.attrib or len(p):
                        fail("project-props", "%s: property %s is outside the allowlist (Nullable, warnings and analysis are inherited from the root props)" % (rel, p.tag))
                    elif (p.text or "").strip() not in PROPS_OK[p.tag]:
                        fail("project-props", "%s: property %s has an unexpected value %r" % (rel, p.tag, (p.text or "").strip()))
            elif c.tag == "ItemGroup" and not c.attrib:
                for it in c:
                    if it.tag not in ITEM_ATTRS or len(it):
                        fail("project-props", "%s: item %s is outside the allowlist" % (rel, it.tag)); continue
                    if set(it.attrib) - ITEM_ATTRS[it.tag] or "Include" not in it.attrib:
                        fail("project-props", "%s: %s carries attributes outside the allowlist (%s) (versions are central)" % (rel, it.tag, sorted(set(it.attrib) - ITEM_ATTRS[it.tag])))
                    if it.tag == "FrameworkReference" and not (rel.endswith("Svc.Shell.csproj") or (rel.endswith("Svc.Tests.csproj") and it.get("Include") == "Microsoft.AspNetCore.App")):
                        fail("project-props", "%s: FrameworkReference is allowed in the shell project only (and Microsoft.AspNetCore.App in the test project, which hosts the shell)" % rel)
                    if it.tag == "Using" and "tests/" in rel:
                        for tok in include_tokens(it):
                            if not re.fullmatch(r"[A-Za-z_]\w*(\.[A-Za-z_]\w*)*", tok):
                                fail("project-props", "%s: <Using Include=%r> is not a plain namespace identifier" % (rel, tok))
                            elif tok not in USING_OK and tok not in unit_namespaces():
                                fail("project-props", "%s: <Using Include=%r> is a global using outside the allowlist of namespaces a test may use (the same list as a `using` directive, plus the namespaces the unit's src declares)" % (rel, tok))
                    if it.tag == "Content":
                        if dict(it.attrib) != CONTENT_PIN or "tests/" not in rel:
                            fail("project-props", "%s: Content must be exactly the pinned observability copy in the test project" % rel)
                        continue
                    for tok in include_tokens(it):
                        if tok == "" or re.search(r"[*?$%\[\]]", tok):
                            fail("project-props", "%s: %s Include %r is empty, a wildcard or a property reference" % (rel, it.tag, tok))
                        if it.tag == "ProjectReference":
                            tgt = resolve(rel, tok)
                            if tgt.startswith("..") or tgt.startswith("/") or tgt not in GRAPH:
                                fail("project-props", "%s: ProjectReference %r resolves outside the pinned projects" % (rel, tok))
            else:
                fail("project-props", "%s: element %s is outside the allowlist (no Import, Target, UsingTask, Choose, Sdk, conditional group)" % (rel, c.tag))

@rule("zones")
def _():
    for rel, want in GRAPH.items():
        root = xml(rel, "zones")
        if root is None:
            continue
        got = set()
        for e in root.iter("ProjectReference"):
            for tok in include_tokens(e):
                got.add(resolve(rel, tok))
        if got != want:
            fail("zones", "%s project references %s, the zone graph says %s" % (rel, sorted(got), sorted(want)))
        pk = [e.get("Include") for e in root.iter("PackageReference")]
        if (rel.startswith("src/Svc.Core") or rel.startswith("src/Svc.Orchestration")) and pk:
            fail("zones", "%s package references %s: the inner zones stay free of packages" % (rel, pk))
        ivt = [t for e in root.iter("InternalsVisibleTo") for t in include_tokens(e)]
        if ivt and (not rel.endswith("Svc.Shell.csproj") or ivt != ["Svc.Tests"]):
            fail("zones", "%s: InternalsVisibleTo %s (only the shell, only for Svc.Tests)" % (rel, ivt))
    sl = rd("Svc.slnx", "zones") or ""
    for rel in CSPROJ:
        if rel not in sl:
            fail("zones", "Svc.slnx does not list %s" % rel)
    t = rd("tests/Svc.Tests/Architecture/BoundaryTests.cs")
    u = rd("tests/Svc.Tests/Support/UnitFiles.cs") or ""
    if t is None or "ReferencedAssemblyNames" not in t or "DoesNotContain" not in t or "GetReferencedAssemblies" not in u:
        fail("zones", "no boundary test (tests/Svc.Tests/Architecture/BoundaryTests.cs must assert the referenced assemblies)")

def hole_end(s, j):
    """Index just past the `}` closing the interpolation hole whose `{` is at s[j] (nesting and quotes counted)."""
    depth, n = 0, len(s)
    while j < n:
        c = s[j]
        if c == "{":
            depth += 1
        elif c == "}":
            depth -= 1
            if depth == 0:
                return j + 1
        elif c == '"':
            j += 1
            while j < n and s[j] != '"':
                j += 2 if s[j] == "\\" else 1
        j += 1
    return n

def strip_cs(s):
    """Blank comments and the CONTENT of string/char literals (newlines kept); the code inside interpolation holes
    ($"{...}") is KEPT, so a banned call hidden in a hole is still seen. Directives stay."""
    out, i, n = [], 0, len(s)
    while i < n:
        c = s[i]
        two = s[i:i + 2]
        if two == "//":
            while i < n and s[i] != "\n":
                i += 1
        elif two == "/*":
            j = s.find("*/", i + 2)
            j = n if j < 0 else j + 2
            out.append(" " + "\n" * s.count("\n", i, j)); i = j
        elif re.match(r'[$@]*"""', s[i:i + 6]) or c == '"' or re.match(r'[$@]+"', s[i:i + 3]):
            prefix = s[i:s.index('"', i)]
            interp, verbatim = "$" in prefix, "@" in prefix
            st = s.index('"', i)
            raw = s.startswith('"""', st)
            q = 3 if raw else 1
            if raw:
                while s.startswith('"', st + q):
                    q += 1
            j = st + q
            keep = []
            while j < n:
                if raw:
                    if s.startswith('"' * q, j):
                        j += q
                        break
                elif verbatim and s.startswith('""', j):
                    j += 2; continue
                elif not verbatim and s[j] == "\\":
                    j += 2; continue
                elif s[j] == '"':
                    j += 1
                    break
                elif s[j] == "\n" and not verbatim:
                    break
                if interp and s[j] == "{":
                    if s.startswith("{{", j):
                        j += 2; continue
                    k = hole_end(s, j)
                    keep.append(" " + strip_cs(s[j + 1:k - 1]) + " "); j = k; continue
                j += 1
            out.append('""' + "".join(keep) + "\n" * s.count("\n", i, j)); i = j
        elif c == "'":
            j = i + 1
            while j < n and s[j] != "'" and s[j] != "\n":
                j += 2 if s[j] == "\\" else 1
            out.append("''"); i = j + 1
        else:
            out.append(c); i += 1
    return "".join(out)

def strip_cs_keep(t):
    """Like strip_cs but the Skip reason string is blanked too: only the marker matters."""
    return strip_cs(t)

def cited_problem(body, name):
    """Why a test cited by production.yaml would not RUN (None when it does): xunit runs a public [Fact]/[Theory]
    without Skip/Explicit, non-generic, in a public non-abstract class (and every enclosing class)."""
    code = strip_cs(body)
    m = re.search(r"\b%s\s*(<|\()" % re.escape(name), code)
    if not m:
        return "is not found"
    if m.group(1) == "<":
        return "is generic (xunit does not run a generic test method)"
    head = code[:m.start()]
    cut = max(head.rfind(";"), head.rfind("}"), head.rfind("{"))
    chunk = head[cut + 1:]
    attrs = re.findall(r"\[[^\]]*\]", chunk)
    main = [a for a in attrs if re.search(r"\b(Fact|Theory)\b", a)]
    if not main:
        return "has no [Fact] or [Theory] attribute"
    if any(re.search(r"\b(Skip|Explicit)\b", a) for a in main):
        return "is marked Skip or Explicit"
    if any(re.search(r"\bTheory\b", a) for a in main) and not any(re.search(r"\b(InlineData|MemberData|ClassData)\b", a) for a in attrs):
        return "is a [Theory] without InlineData/MemberData/ClassData"
    mods = re.sub(r"\[[^\]]*\]", " ", chunk)
    if not re.search(r"\bpublic\b", mods):
        return "is not public"
    for t in re.finditer(r"((?:\b(?:public|internal|private|protected|static|abstract|sealed|partial|file|unsafe)\s+)*)(class|record|struct|interface)\s+\w+[^{;]*\{", code):
        depth, k = 0, t.end() - 1
        while k < len(code):
            depth += (code[k] == "{") - (code[k] == "}")
            if depth == 0:
                break
            k += 1
        if t.start() < m.start() < k:
            if not re.search(r"\bpublic\b", t.group(1)):
                return "is in a class that is not public"
            if re.search(r"\babstract\b", t.group(1)):
                return "is in an abstract class (the runner never instantiates it)"
    return None

def all_cs():
    return [f for f in walk_all() if f.endswith(".cs")]

CORE_BAN = (r"\busing\s+(static\s+)?(global::)?(Microsoft|OpenTelemetry|Svc\.(Orchestration|Shell)|System\.(Net|IO|Diagnostics|Threading|Text\.Json|Data|Reflection|Runtime|Security|Environment|Console|Linq\.Expressions))"
            r"|\bglobal\s*::|\bSystem\s*\.\s*(Net|IO|Diagnostics|Threading|Text\s*\.\s*Json|Data|Reflection|Runtime|Security|Environment|Console|DateTime|TimeProvider|Random|Activator|AppDomain|Type\b)"
            r"|\b(DateTime|DateTimeOffset|TimeProvider|Environment|Console|Random|File|Directory|Path|HttpClient|Process|Thread|Task|Assembly|Activator|AppDomain|Marshal|Stopwatch)\s*\.|\bType\s*\.\s*GetType\b|\bAssembly\s*\.\s*(Load|GetExecuting|GetCalling|GetEntry)"
            r"|\bActivator\b|\bIConfiguration\b|\basync\b|\bawait\b|\bGuid\s*\.\s*NewGuid|\bunsafe\b|\bDllImport\b")
ORCH_BAN = (r"\busing\s+(static\s+)?(global::)?(Microsoft|OpenTelemetry|Svc\.Shell|System\.(Net|IO|Text\.Json|Data|Reflection|Runtime|Security|Environment|Console))"
            r"|\bglobal\s*::|\bSystem\s*\.\s*(Net|IO|Text\s*\.\s*Json|Data|Reflection|Runtime|Security|Environment|Console|DateTime|Random|Activator|AppDomain)"
            r"|\b(DateTime|DateTimeOffset|Environment|Console|Random|File|Directory|Path|HttpClient|Process|Assembly|Activator|AppDomain|Marshal)\s*\.|\bType\s*\.\s*GetType\b|\bActivator\b|\bIConfiguration\b|\bGuid\s*\.\s*NewGuid|\bunsafe\b|\bDllImport\b")
ZONE_BAN = {"src/Svc.Core": CORE_BAN, "src/Svc.Orchestration": ORCH_BAN}

@rule("zone-sources")
def _():
    for z, pat in ZONE_BAN.items():
        files = [f for f in all_cs() if f.startswith(z + "/")]
        if not files:
            fail("zone-sources", "no sources under %s" % z)
        for f in files:
            m = re.search(pat, strip_cs(rd(f) or ""))
            if m:
                fail("zone-sources", "%s uses %r: this zone has no ambient I/O, clock, environment, reflection or web" % (f, m.group(0).strip()))

# Names a test project must never declare: the test framework's own, the core's and the unit's (a type of the same simple name in
# the tests' namespace SHADOWS the framework's or the unit's: `class FactAttribute : Xunit.FactAttribute { Skip = ... }` makes
# every [Fact] of the namespace a skipped test and `dotnet test` still exits 0).
FRAMEWORK_NAMES = {"Fact", "FactAttribute", "Theory", "TheoryAttribute", "InlineData", "InlineDataAttribute", "MemberData", "MemberDataAttribute",
    "ClassData", "ClassDataAttribute", "DataAttribute", "Assert", "Skip", "Trait", "TraitAttribute", "Collection", "CollectionAttribute",
    "CollectionDefinition", "CollectionDefinitionAttribute", "BeforeAfterTestAttribute", "Xunit", "Record", "Assume", "TestMethod", "TestClass",
    "ITestOutputHelper", "IClassFixture", "ICollectionFixture", "IAsyncLifetime", "Task", "String", "Object", "Exception", "Func", "Action",
    "Console", "File", "Path", "Directory", "Environment", "Process", "Assembly", "Type", "Activator", "AppContext", "AppDomain", "Guid",
    "DateTime", "TimeProvider", "Random", "Thread", "Stopwatch", "HttpClient", "Uri"}
# the Skip PROPERTY of an attribute, Assert.Skip*, Skip.If/Unless and the dynamic-skip names: LINQ's `.Skip(n)` is none of them
SKIP_RX = re.compile(r"\bSkip\s*=|\bAssert\s*\.\s*Skip|\bSkip\s*\.\s*(If|Unless)\b|\b(SkipWhen|SkipUnless|SkipType|SkipReason|DynamicSkip|SkipTestWithoutData|SkipExceptions)\b")
TYPE_DECL = re.compile(r"\b(?:class|struct|interface|enum|record(?:\s+(?:class|struct))?|delegate\s+[\w<>\[\],.?]+)\s+@?([A-Za-z_]\w*)")

@rule("test-types")
def _():
    src_names = set()
    for f in all_cs():
        if f.startswith("src/"):
            src_names |= set(TYPE_DECL.findall(strip_cs(rd(f) or "")))
    for f in walk("tests", ".cs"):
        code = strip_cs(rd(f) or "")
        for n in TYPE_DECL.findall(code):
            if n in FRAMEWORK_NAMES or n in src_names:
                fail("test-types", "%s declares type %s, a name of the test framework, the base library or the unit's own code: it would shadow that type for the namespace" % (f, n))
        if SKIP_RX.search(code):
            fail("test-types", "%s mentions Skip: no test file may skip, anywhere (a skipped test is a test that cannot fail)" % f)
        if re.search(r"\b(?:class|record(?:\s+class)?)\s+@?\w+\s*(<[^>]*>)?\s*:[^{;]*(Fact|Theory|Data|BeforeAfterTest)\w*", blank_ctor_params(code)):
            fail("test-types", "%s declares a class derived from an xunit attribute type (Fact/Theory/Data): custom test attributes are refused" % f)
        if re.search(r"\busing\s+(static\s+)?\w+\s*=\s*[\w.]*(Fact|Theory)\w*\s*;", code):
            fail("test-types", "%s aliases a Fact/Theory type with a using alias" % f)

def source_tests():
    """{Class.Method} of every [Fact]/[Theory] method in the test sources (innermost enclosing class, nested classes included)."""
    out = set()
    for f in walk("tests", ".cs"):
        code = strip_cs(rd(f) or "")
        spans = []
        for t in re.finditer(r"\b(?:class|record|struct)\s+(\w+)[^{;]*\{", code):
            depth, k = 0, t.end() - 1
            while k < len(code):
                depth += (code[k] == "{") - (code[k] == "}")
                if depth == 0:
                    break
                k += 1
            spans.append((t.start(), k, t.group(1)))
        for m in re.finditer(r"\[\s*(?:Fact|Theory)\b[^\]]*\]", code):
            i = m.end()
            while True:  # skip the attribute lists that follow, balanced (an argument may hold brackets: new string[0])
                while i < len(code) and code[i].isspace():
                    i += 1
                if i < len(code) and code[i] == "[":
                    depth = 0
                    while i < len(code):
                        depth += (code[i] == "[") - (code[i] == "]")
                        i += 1
                        if depth == 0:
                            break
                else:
                    break
            h = re.match(r"[^;{(]*?(\w+)\s*(?:<[^>]*>)?\s*\(", code[i:])
            inner = [sp for sp in spans if sp[0] < m.start() < sp[1]]
            if h and inner:
                out.add(max(inner, key=lambda sp: sp[0])[2] + "." + h.group(1))
    return out

@rule("results")
def _():
    if not TRX:
        if ONLY == "results":
            fail("results", "no --trx FILE given")
        return
    try:
        root = ET.parse(TRX).getroot()
    except (OSError, ET.ParseError) as e:
        return fail("results", "the results file %s cannot be read: %s" % (TRX, e))
    ns = {"t": "http://microsoft.com/schemas/VisualStudio/TeamTest/2010"}
    got, bad = {}, []
    for r in root.iterfind(".//t:Results/t:UnitTestResult", ns):
        name = re.sub(r"\(.*$", "", r.get("testName", ""), flags=re.S).replace("+", ".")
        parts = name.split(".")
        key = ".".join(parts[-2:])
        got.setdefault(key, []).append(r.get("outcome"))
    for k, outs in sorted(got.items()):
        for o in outs:
            if o != "Passed":
                bad.append("%s is %s" % (k, o))
    c = root.find(".//t:ResultSummary/t:Counters", ns)
    if c is None:
        return fail("results", "the results file has no ResultSummary counters")
    total, executed, passed = (int(c.get(x, "-1")) for x in ("total", "executed", "passed"))
    nexec = sum(len(v) for v in got.values())
    if not (total == executed == passed == nexec) or total <= 0:
        bad.append("counters disagree: total=%d executed=%d passed=%d listed=%d (every test must be executed and passed, none skipped)" % (total, executed, passed, nexec))
    want = source_tests()
    if want != set(got):
        bad.append("discovery differs: only in the sources %s; only in the results %s" % (sorted(want - set(got))[:5], sorted(set(got) - want)[:5]))
    if CONSOLE:
        try:
            lines = [l for l in open(CONSOLE, encoding="utf-8", errors="replace").read().split("\n") if re.match(r"^(Passed|Failed)!\s+- Failed:", l)]
        except OSError as e:
            lines = []
            bad.append("the console capture %s cannot be read: %s" % (CONSOLE, e))
        sums = [tuple(int(x) for x in re.search(r"Failed:\s*(\d+), Passed:\s*(\d+), Skipped:\s*(\d+), Total:\s*(\d+)", l).groups()) for l in lines if re.search(r"Failed:\s*(\d+), Passed:\s*(\d+), Skipped:\s*(\d+), Total:\s*(\d+)", l)]
        if not sums:
            bad.append("the console capture holds no `Passed! - Failed: .., Passed: .., Skipped: .., Total: ..` summary line")
        else:
            cf, cp, cs, ct = (sum(x[i] for x in sums) for i in range(4))
            if (cf, cs) != (0, 0) or not (cp == ct == total):
                bad.append("the console summary (failed %d, passed %d, skipped %d, total %d) disagrees with the report (total %d)" % (cf, cp, cs, ct, total))
    for b in bad:
        fail("results", b)

@rule("origins")
def _():
    lock = rd("image.lock", "origins") or ""
    for key, want in (("SDK_IMAGE", ORIGINS["sdk_image_repo"]), ("RUNTIME_IMAGE", ORIGINS["runtime_image_repo"])):
        m = re.search(r"^%s=([^@\s:]+)" % key, lock, re.M)
        if not m or m.group(1) != want:
            fail("origins", "image.lock %s does not come from %s (the origin table in this script)" % (key, want))
    cfg = rd("nuget.config", "origins") or ""
    urls = re.findall(r'<add\s+key="[^"]*"\s+value="([^"]*)"', cfg)
    if not urls or any(u != ORIGINS["nuget_source"] for u in urls):
        fail("origins", "nuget.config names a package source other than %s" % ORIGINS["nuget_source"])

# ---- test sources are an ALLOWLIST of what a test may express (the sixth lesson): the unit's own code, the assertion API, pure value
# types and the test host types the shipped tests use. The two files that need files and reflection are exempt BY FILE and pinned
# by digest (PIN_FILES): editing one moves a pin, which the base-ref check refuses in a unit change.
TEST_EXEMPT = {
    "tests/Svc.Tests/Architecture/BoundaryTests.cs": set(),
    "tests/Svc.Tests/Http/ObservabilityContractTests.cs": set(),
    "tests/Svc.Tests/Support/UnitFiles.cs": {"System.Reflection", "System.Xml.Linq", "System.IO"},
}
USING_OK = {"System", "System.Collections.Generic", "System.Linq", "System.Threading.Tasks", "System.Text", "System.Text.RegularExpressions",
    "System.Globalization", "System.Diagnostics", "System.Diagnostics.Metrics", "System.Net", "System.Net.Http", "System.Collections.Immutable",
    "System.Threading", "Xunit", "CsCheck", "Microsoft.Extensions.Logging", "Microsoft.Extensions.DependencyInjection",
    "Microsoft.AspNetCore.Builder", "Microsoft.AspNetCore.Hosting.Server", "Microsoft.AspNetCore.Hosting.Server.Features"}
BASE_OK = {"IDisposable", "IAsyncDisposable", "IAsyncLifetime", "IClassFixture"}  # plus the unit's own interfaces and types
SYS_BAN = ("System.Reflection", "System.IO", "System.Runtime", "System.Diagnostics.Process", "System.Environment", "System.AppDomain", "System.Activator",
    "System.Console", "System.Security", "System.Threading.Thread", "System.Net.Sockets", "System.Type", "System.AppContext", "System.GC", "System.Xml")
ID_ALWAYS = re.compile(r"\b(dynamic|Activator|AppDomain|Environment|Process|Marshal|Thread|ThreadPool|Console|GC|NativeLibrary|DllImport|ModuleInitializer|Debugger|SetCurrentDirectory)\b")
ID_EXEMPT_OK = re.compile(r"\b(File|Directory|Path|FileInfo|DirectoryInfo|FileStream|StreamReader|StreamWriter|AppContext|Assembly|MethodInfo|BindingFlags|typeof)\b|\.\s*GetType\s*\(")
LIT_RX = re.compile(r'"[^"\n]*(/proc|/tmp/|gates/|/dev/)[^"\n]*"')
TEST_BAD_FILES = re.compile(r"(?i)(^|/)(xunit\.runner[^/]*\.json|[^/]*\.runsettings|[^/]*\.testsettings|[^/]*\.rsp|[^/]*\.props|[^/]*\.targets|Directory\.[^/]*)$")
HDR = re.compile(r"\b(?:class|struct|record(?:\s+(?:class|struct))?|interface)\s+@?(\w+)\s*(?:<[^>{;]*>)?\s*(?:\([^)]*\))?\s*:\s*([^{;]*)")

def blank_ctor_params(code):
    """Blank the (balanced, arbitrarily nested) parameter list of a primary constructor / positional record so the header scans see `class L : Base`."""
    out, i = [], 0
    for m in re.finditer(r"\b(?:class|struct|record(?:\s+(?:class|struct))?)\s+@?\w+\s*(?:<[^>{;]*>)?\s*\(", code):
        if m.end() <= i:
            continue
        depth, j = 1, m.end()
        while j < len(code) and depth:
            depth += {"(": 1, ")": -1}.get(code[j], 0)
            j += 1
        out.append(code[i:m.end() - 1]); out.append(re.sub(r"[^\n]", " ", code[m.end() - 1:j])); i = j
    out.append(code[i:])
    return "".join(out)

@rule("test-sources")
def _():
    src_names = set()
    for f in all_cs():
        if f.startswith("src/"):
            src_names |= set(TYPE_DECL.findall(strip_cs(rd(f) or "")))
    for f in walk_all():
        if f.startswith("tests/") and TEST_BAD_FILES.search(f):
            fail("test-sources", "%s: a runner/props/targets/response file under tests/ is refused (test configuration is pinned infrastructure)" % f)
    for f in walk("tests", ".cs"):
        raw = rd(f) or ""
        code = strip_cs(raw)
        extra = TEST_EXEMPT.get(f, set())
        for m in re.finditer(r"\b(global\s+)?using\s+(static\s+)?(\w+\s*=\s*)?([\w.]+)\s*;", code):
            ns = m.group(4)
            if m.group(1) and f not in TEST_EXEMPT:
                fail("test-sources", "%s: `global using` is refused in test sources (it widens every file's namespaces; only the csproj Using allowlist may): %s" % (f, m.group(0).strip()))
            elif m.group(2) or m.group(3):
                fail("test-sources", "%s: `using static` and using aliases are refused in test sources (%s)" % (f, m.group(0).strip()))
            elif ns not in USING_OK and not ns.startswith("Svc.") and ns not in extra:
                fail("test-sources", "%s: `using %s` is not on the allowlist of namespaces a test may use" % (f, ns))
        for m in re.finditer(r"\b(?:global\s*::\s*)?((?:System|Xunit|Microsoft|Svc|CsCheck)(?:\s*\.\s*[A-Za-z_]\w*)+)", code):
            q = re.sub(r"\s+", "", m.group(1))
            if q.startswith("Xunit.") and q.split(".")[1] in ("Sdk", "Abstractions", "v3", "Runner"):
                fail("test-sources", "%s: `%s` names the xunit extension surface (Xunit.Sdk/Abstractions/v3): custom frameworks, sinks and discoverers are refused" % (f, q))
            elif q.startswith("System.") and any(q == b or q.startswith(b + ".") for b in SYS_BAN) and not any(q == e or q.startswith(e + ".") for e in extra):
                fail("test-sources", "%s: `%s` is a System namespace/type a test may not name" % (f, q))
            elif q.startswith("Microsoft.") and not any(q.startswith(u + ".") or q == u for u in USING_OK):
                fail("test-sources", "%s: `%s` is not on the allowlist (Microsoft namespaces)" % (f, q))
        for m in re.finditer(r"\bnamespace\s+([^;{]*?)\s*[;{]", code):
            nm = re.sub(r"\s+", "", m.group(1))
            if not re.fullmatch(r"Svc\.Tests(\.[A-Za-z_]\w*)*", nm):
                fail("test-sources", "%s: `namespace %s` is refused in a test source: a test declares only the test project's own namespace (Svc.Tests...), never Xunit, Xunit.Sdk or another library's" % (f, nm))
        if re.search(r"\[\s*(assembly|module)\s*:", code):
            fail("test-sources", "%s: no [assembly: ...] or [module: ...] attribute in a test project (it configures the test framework itself)" % f)
        if re.search(r"\bstatic\s+[A-Za-z_]\w*\s*\(\s*\)\s*(\{|=>)", code):
            fail("test-sources", "%s: no static constructor in a test project (it runs code at load time)" % f)
        for m in HDR.finditer(blank_ctor_params(code)):
            for b in [x.strip() for x in re.split(r",(?![^<]*>)", re.sub(r"\bwhere\b.*$", "", m.group(2), flags=re.S)) if x.strip()]:
                last = re.sub(r"<.*$", "", b.split(".")[-1].strip(), flags=re.S).strip()
                if last not in BASE_OK and last not in src_names:
                    fail("test-sources", "%s: type %s derives from or implements %s, which is not on the allowlist of base types (none, IDisposable, IAsyncDisposable, IAsyncLifetime, IClassFixture, the unit's own types)" % (f, m.group(1), last))
        m = ID_ALWAYS.search(code)
        if m:
            fail("test-sources", "%s: `%s` is refused in test sources (process, environment, threads, dynamic, native code)" % (f, m.group(0)))
        if not extra and f not in TEST_EXEMPT:
            m = ID_EXEMPT_OK.search(code)
            if m:
                fail("test-sources", "%s: `%s` is refused in test sources (files, reflection): only the pinned boundary/observability tests may" % (f, m.group(0).strip()))
        m = LIT_RX.search(raw)
        if m:
            fail("test-sources", "%s: the string literal %s names a process-filesystem, temp or gate path" % (f, m.group(0)[:40]))

# ---- spelling: the text rules above read SOURCE TEXT, and C# lets one symbol be spelled many ways. Outside string/char literals and
# comments (strip_cs blanks both, keeps interpolation holes) a unit has no use for a backslash (the only legal one there is a
# unicode escape in an identifier or keyword: `using Xunit.\u0053dk;`), for `@` (a verbatim identifier: `@class`, `@Xunit`) or for a
# non-ASCII character (homoglyphs). #region/#endregion text is a comment. The compiled-level ban list is the load-bearing layer;
# this one keeps the text rules honest and the sources readable.
@rule("spelling")
def _():
    for f in all_cs():
        if re.search(r'\$\$+"""', rd(f) or ""):
            fail("spelling", "%s: a `$$\"\"\"` raw interpolated string (its holes are `{{`: the scanner's tokenizer does not model it, so it is refused in unit sources)" % f)
        for n, ln in enumerate(strip_cs(rd(f) or "").split("\n"), 1):
            if re.match(r"\s*#\s*(region|endregion)\b", ln):
                continue
            if "\\" in ln:
                fail("spelling", "%s:%d: a backslash outside a string, char literal or comment (a unicode escape in an identifier or keyword hides a name from every text rule): spell it out" % (f, n))
            if "@" in ln:
                fail("spelling", "%s:%d: `@` outside a string literal (a verbatim identifier such as @class hides a name from every text rule): rename it" % (f, n))
            if re.search(r"[^\x00-\x7f]", ln):
                fail("spelling", "%s:%d: a non-ASCII character outside a string literal or comment (homoglyph identifiers): use ASCII identifiers" % (f, n))

@rule("workflow-base-check")
def _():
    t = rd(".github/workflows/dotnet-unit.yml", "workflow-base-check")
    if t is None:
        return
    want = ['git show "origin/${BASE_REF}:${p}gates/base-check.sh" > "$RUNNER_TEMP/base-check.sh"', 'BASE_CHECK_UNIT="$PWD" bash "$RUNNER_TEMP/base-check.sh"']
    for w in want:
        if w not in t:
            fail("workflow-base-check", "the workflow must run the BASE ref's copy of gates/base-check.sh (missing: %s)" % w)
    runs = [l for l in t.split("\n") if re.search(r"\bbash\s+gates/base-check\.sh", l)]
    if len(runs) != 1 or not re.search(r"\belse\b[^\n]*bash gates/base-check\.sh", runs[0]):
        fail("workflow-base-check", "the head copy of gates/base-check.sh may run only as the `else` fallback when the base ref has no copy (a PR that edits it must not grade itself)")

@rule("workflow-schedule")
def _():
    t = rd(".github/workflows/dotnet-unit.yml", "workflow-schedule")
    if t is None:
        return
    if re.search(r"^\s*schedule:|\bcron:", t, re.M):
        fail("workflow-schedule", "the workflow defines a schedule (no scheduled workflows: the audit runs in `make verify` on every pull request and push)")

PRAGMA_OK = {("src/Svc.Shell/Platform/ServiceConfig.cs", "RS0030")}

@rule("suppressions")
def _():
    for f in all_cs():
        raw = rd(f) or ""
        # Roslyn's generated-code heuristics (Microsoft.CodeAnalysis GeneratedCodeUtilities.IsGeneratedCode): file names
        # TemporaryGeneratedFile_*, *.designer.cs, *.generated.cs, *.g.cs, *.g.i.cs, and a leading comment containing
        # "<autogenerated" or "<auto-generated" (case-insensitive); plus [GeneratedCode]/[CompilerGenerated] below.
        if re.search(r"(?i)<\s*auto-?generated", raw):
            fail("suppressions", "%s carries an <auto-generated> header (Roslyn skips analyzers and nullable analysis there)" % f)
        if re.search(r"(?i)(\.(g|g\.i|generated|designer)\.cs$|(^|/)TemporaryGeneratedFile_[^/]*$)", f):
            fail("suppressions", "%s is a generated-code file name (*.g.cs, *.generated.cs, *.designer.cs are skipped by the analyzers; also *.g.i.cs and TemporaryGeneratedFile_*)" % f)
        code = strip_cs(raw)
        if re.search(r"\b(GeneratedCode|CompilerGenerated)(Attribute)?\b", code):
            fail("suppressions", "%s uses GeneratedCode/CompilerGenerated (generated-code attributes exempt a type from the analyzers)" % f)
        for n, ln in enumerate(code.split("\n"), 1):
            s = ln.strip()
            if s.startswith("#"):
                m = re.fullmatch(r"#\s*pragma\s+warning\s+(disable|restore)\s+([A-Za-z0-9]+(?:\s*,\s*[A-Za-z0-9]+)*)", s)
                if m:
                    for code_id in re.split(r"\s*,\s*", m.group(2)):
                        if (f, code_id) not in PRAGMA_OK:
                            fail("suppressions", "%s:%d: #pragma warning %s %s is not allowlisted" % (f, n, m.group(1), code_id))
                elif not re.fullmatch(r"#\s*(region\b.*|endregion\b.*)", s):
                    fail("suppressions", "%s:%d: directive %r is refused (#nullable, blanket #pragma, #if, #define and the rest change what the compiler sees)" % (f, n, s[:40]))
        if re.search(r"\b(Unconditional)?SuppressMessage(Attribute)?\b", code):
            fail("suppressions", "%s: SuppressMessage in some spelling (no suppression attribute is allowlisted)" % f)
    for rel in csprojs() + ["Directory.Packages.props"]:
        t = rd(rel) or ""
        if re.search(r"(?i)<\s*(NoWarn|WarningsAsErrors|WarningLevel|TreatWarningsAsErrors|Nullable|RunAnalyzers|AnalysisLevel|AnalysisMode|EnforceCodeStyleInBuild|NullableContextOptions)\b", t):
            fail("suppressions", "%s sets NoWarn/WarningLevel/Nullable/analysis outside the single root props file" % rel)

CONFIG_PAT = (r"GetEnvironmentVariable|GetEnvironmentVariables|AddEnvironmentVariables|IConfiguration|IConfigurationRoot|ConfigurationManager|\.\s*Configuration\b"
              r"|GetConnectionString|GetSection\s*\(|GetValue\s*<|ExpandEnvironmentVariables|\bIOptions|\bBind\s*\(")
CONFIG_FILE = "src/Svc.Shell/Platform/ServiceConfig.cs"

@rule("env-one-place")
def _():
    readers = sorted(f for f in all_cs() if f.startswith("src/") and re.search(CONFIG_PAT, strip_cs(rd(f) or "")))
    if readers != [CONFIG_FILE]:
        fail("env-one-place", "environment/configuration read in: %s (must be only %s)" % (readers, CONFIG_FILE))

def vkey(v):
    return tuple(int(x) for x in re.findall(r"\d+", re.split(r"[-+]", v)[0])[:4])

@rule("lock-files")
def _():
    cen = xml("Directory.Packages.props", "lock-files")
    central = {e.get("Include"): e.get("Version") for e in cen.iter("PackageVersion")} if cen is not None else {}
    seen, allentries = {}, []
    for rel in csprojs():
        lk = posixpath.join(posixpath.dirname(rel), "packages.lock.json")
        j = js(lk, "lock-files")
        if j is None:
            continue
        root = xml(rel, "lock-files")
        want = set(ANALYZERS) | ({e.get("Include") for e in root.iter("PackageReference")} if root is not None else set())
        if not isinstance(j, dict) or j.get("version") not in (1, 2) or not isinstance(j.get("dependencies"), dict) or not j["dependencies"]:
            fail("lock-files", "%s is not a version 1/2 lock with dependencies" % lk); continue
        for tfm, deps in j["dependencies"].items():
            if tfm != "net10.0":
                fail("lock-files", "%s: target %s is not net10.0" % (lk, tfm))
            direct = set()
            for name, e in deps.items():
                typ = e.get("type")
                if typ not in ("Direct", "Transitive", "CentralTransitive", "Project"):
                    fail("lock-files", "%s: %s has unknown type %r" % (lk, name, typ)); continue
                if typ == "Project":
                    continue
                res = e.get("resolved", "")
                if not re.fullmatch(r"\d+\.\d+\.\d+(\.\d+)?(-[0-9A-Za-z.-]+)?", res or ""):
                    fail("lock-files", "%s: %s resolved %r is not an exact version" % (lk, name, res))
                if not re.fullmatch(r"[A-Za-z0-9+/]+={0,2}", e.get("contentHash", "") or ""):
                    fail("lock-files", "%s: %s has no contentHash" % (lk, name))
                if name in central and res != central[name]:
                    fail("lock-files", "%s: %s resolved %s but the central version is %s (lock is stale)" % (lk, name, res, central[name]))
                if typ == "Direct":
                    direct.add(name)
                    req = e.get("requested", "")
                    if req and req != "[%s, )" % central.get(name, "?"):
                        fail("lock-files", "%s: %s requested %r is not the exact central version (a range or floating version)" % (lk, name, req))
                prev = seen.get(name)
                if prev and (prev[0] != res or prev[1] != e.get("contentHash")):
                    fail("lock-files", "%s: %s resolves %s here but %s in %s (one version and hash per package)" % (lk, name, res, prev[0], prev[2]))
                seen.setdefault(name, (res, e.get("contentHash"), lk))
                allentries.append((lk, name, res, e.get("dependencies") or {}))
            if direct != want:
                fail("lock-files", "%s: direct set %s differs from the project's references %s (lock is stale)" % (lk, sorted(direct), sorted(want)))
    for lk, name, res, deps in allentries:
        for dep, rng in deps.items():
            m = re.match(r"[\[(]\s*([0-9][^,\s)\]]*)", rng or "")
            if dep in seen and m and vkey(seen[dep][0]) < vkey(m.group(1)):
                fail("lock-files", "%s: %s needs %s >= %s but the lock resolves %s (the lock is inconsistent)" % (lk, name, dep, m.group(1), seen[dep][0]))

@rule("config-keys")
def _():
    cfg, rm = rd(CONFIG_FILE, "config-keys"), rd("README.md", "config-keys")
    if cfg is None or rm is None:
        return
    m = re.search(r"Keys\s*=\s*\[(.*?)\];", cfg, re.S)
    keys = set(re.findall(r'"((?:SVC|SHUTDOWN)_[A-Z_]+)"', m.group(1))) if m else set()
    doc = set(re.findall(r"`((?:SVC|SHUTDOWN)_[A-Z_]+)`", rm))
    if len(keys) < 5:
        fail("config-keys", "ServiceConfig.Keys holds only %d keys (unparsed)" % len(keys))
    for k in sorted(doc - keys):
        fail("config-keys", "%s is documented but not in ServiceConfig.Keys" % k)
    for k in sorted(keys - doc):
        fail("config-keys", "%s is read but not documented in the README" % k)
    for k in keys:
        if cfg.count('"%s"' % k) < 2:
            fail("config-keys", "%s is listed in Keys but never parsed" % k)

def yaml_names(rel, r):
    t = rd(rel, r)
    return re.findall(r"^- name: (\S+)$", t, re.M) if t is not None else []

@rule("observability")
def _():
    mm = yaml_names("observability/emitted-metrics.yaml", "observability")
    if len(mm) < 3 or any(not re.fullmatch(r"svc_[a-z_]+", m) for m in mm):
        fail("observability", "metrics must be >= 3 and named svc_[a-z_]+: %s" % mm)
    src = "\n".join(rd(f) or "" for f in all_cs() if f.startswith("src/"))
    code = set(re.findall(r'Create(?:Counter|UpDownCounter|Histogram|Gauge|ObservableGauge|ObservableCounter|ObservableUpDownCounter)(?:<[^>]*>)?\(\s*"([^"]+)"', src))
    if code != set(mm):
        fail("observability", "metrics in src %s differ from the manifest %s" % (sorted(code), sorted(mm)))
    sm = yaml_names("observability/spans.yaml", "observability")
    orch = "\n".join(rd(f) or "" for f in all_cs() if f.startswith("src/Svc.Orchestration/"))
    spans = set(re.findall(r'"(svc\.[a-z_.]+)"', orch))
    if spans != set(sm) or not sm:
        fail("observability", "spans in src %s differ from the manifest %s" % (sorted(spans), sorted(sm)))
    for needle in ("AddAspNetCoreInstrumentation", "AddHttpClientInstrumentation", "AddMeter", "AddSource"):
        if needle not in src:
            fail("observability", "the host does not wire OpenTelemetry (%s missing)" % needle)
    for ep in ('"/healthz"', '"/readyz"', '"/metrics"'):
        if ep not in src:
            fail("observability", "endpoint %s is not mapped" % ep)
    if "[LoggerMessage" not in src:
        fail("observability", "no source-generated log methods")

@rule("alert-rules")
def _():
    """When a rules file exists: its test, the pinned promtool image and the runbook must exist and agree."""
    def yml_lines(src):
        return [(len(x) - len(x.lstrip()), x.strip()) for x in src.splitlines() if x.strip() and not x.lstrip().startswith("#")]
    files_all = walk_all()
    rules_files = [x for x in files_all if re.fullmatch(r"observability/alerts/[a-z-]+\.rules\.yml", x)]
    tests_files = [x for x in files_all if re.fullmatch(r"observability/alerts/[a-z-]+\.rules\.test\.yml", x)]
    for tf in tests_files:
        if tf.replace(".rules.test.yml", ".rules.yml") not in rules_files:
            fail("alert-rules", "%s has no sibling rules file" % tf)
    if not rules_files:
        return
    lock = {}
    for ln in (rd("observability/image.lock") or "").splitlines():
        mt = re.fullmatch(r"\s*(prometheus\.(?:image|tag|digest))\s*=\s*(\S+)\s*", ln)
        if mt:
            lock.setdefault(mt.group(1), []).append(mt.group(2))
    for k in ("prometheus.image", "prometheus.tag", "prometheus.digest"):
        if len(lock.get(k, [])) != 1:
            fail("alert-rules", "observability/image.lock needs exactly one %s line" % k)
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", (lock.get("prometheus.digest") or [""])[0]):
        fail("alert-rules", "observability/image.lock prometheus.digest is not sha256: + 64 hex")
    if "latest" in lock.get("prometheus.tag", []):
        fail("alert-rules", "observability/image.lock prometheus.tag must not be latest")
    runbook = rd("observability/RUNBOOK.md")
    if runbook is None:
        fail("alert-rules", "observability/RUNBOOK.md is missing")
    anchors, fence = set(), None  # fence: (char, length) of the open CommonMark fence
    for ln in (runbook or "").splitlines():
        if fence is not None:
            fm = re.fullmatch(r" {0,3}(`{3,}|~{3,})[ \t]*", ln)
            if fm and fm.group(1)[0] == fence[0] and len(fm.group(1)) >= fence[1]:
                fence = None
            continue
        fm = re.match(r" {0,3}(`{3,}|~{3,})(.*)", ln)
        if fm and not (fm.group(1)[0] == "`" and "`" in fm.group(2)):
            fence = (fm.group(1)[0], len(fm.group(1))); continue
        mt = re.fullmatch(r"## (.+?)\s*", ln)
        if mt:
            anchors.add(re.sub(r" ", "-", re.sub(r"[^a-z0-9 -]", "", mt.group(1).lower())))
    def list_items(lines, k):
        """The items of the YAML list under the key at lines[k], each as a list of (indent, text) with the item's first line
        normalised to its key indent: order of keys inside an item never matters to the caller."""
        a, out, start = lines[k][0], [], k + 1
        blk = []
        for ind, tx in lines[start:]:
            if ind < a or (ind == a and not tx.startswith("- ")):
                break
            blk.append((ind, tx))
        if not blk or not blk[0][1].startswith("- "):
            return out
        ii = blk[0][0]
        for ind, tx in blk:
            if ind == ii and tx.startswith("- "):
                m = re.match(r"- +", tx)
                out.append([(ind + len(m.group(0)), tx[len(m.group(0)):])])
            elif out:
                out[-1].append((ind, tx))
        return out
    def children(item, k):
        """Lines nested under the top key at item[k]."""
        return [(ind, tx) for ind, tx in item[k + 1:k + 1 + next((n for n, (i2, _) in enumerate(item[k + 1:]) if i2 <= item[k][0]), len(item))] ]
    for rf in rules_files:
        tf, base = rf.replace(".rules.yml", ".rules.test.yml"), os.path.basename(rf)
        tsrc = rd(tf)
        fired, quiet, undecl = set(), set(), []
        if tsrc is None:
            fail("alert-rules", "%s has no sibling %s" % (rf, os.path.basename(tf)))
        else:
            tl = yml_lines(tsrc)
            entries_rf, inlist = [], False
            for ind, tx in tl:
                if ind == 0 and tx == "rule_files:":
                    inlist = True; continue
                if inlist and ind == 0 and not tx.startswith("- "):
                    inlist = False
                if inlist and tx.startswith("- "):
                    entries_rf.append(tx[2:].strip().strip("\"'"))
            if entries_rf != [base]:
                fail("alert-rules", "%s rule_files must list exactly %s (found %s)" % (tf, base, entries_rf))
            for k, (ind, tx) in enumerate(tl):
                if tx != "alert_rule_test:":
                    continue
                for item in list_items(tl, k):
                    ki, name, ea = item[0][0], None, None
                    for n, (i2, t2) in enumerate(item):
                        if i2 != ki:
                            continue
                        mt = re.fullmatch(r"alertname: (\S+)", t2)
                        if mt:
                            name = mt.group(1)
                        if t2.startswith("exp_alerts:"):
                            rest = re.sub(r"(^|\s)#.*", "", t2[len("exp_alerts:"):]).strip()  # an inline comment is cut at the first " #" (also inside a quoted flow-list string: that can only leave a still-"[" value, never turn a list into "[ ]")
                            nxt = item[n + 1] if n + 1 < len(item) else (0, "")
                            ea = "[]" if re.fullmatch(r"\[\s*\]", rest) else ("full" if (rest.startswith("[") or (rest == "" and nxt[1].startswith("- ") and nxt[0] >= ki)) else "")
                    if name and ea == "full":
                        fired.add(name)
                    elif name and ea == "[]":
                        quiet.add(name)
                    elif name and name not in undecl:
                        undecl.append(name)
            for name in undecl:
                fail("alert-rules", "%s: the alert_rule_test for %s has no exp_alerts: add `exp_alerts: []` (a quiet case) or `exp_alerts:` with the list of expected alerts (a firing case)" % (os.path.basename(tf), name))
        seen, sev = {}, {}
        rl = yml_lines(rd(rf) or "")
        for k, (ind, tx) in enumerate(rl):
            if tx != "rules:":
                continue
            for item in list_items(rl, k):
                ki, name = item[0][0], None
                for i2, t2 in item:
                    mt = re.fullmatch(r"alert: (\S+)", t2) if i2 == ki else None
                    if mt:
                        name = mt.group(1)
                if name is None:
                    continue
                seen[name] = None
                for n, (i2, t2) in enumerate(item):
                    if i2 != ki:
                        continue
                    kids = children(item, n)
                    if t2 == "annotations:" and kids:
                        for i3, t3 in kids:
                            mt = re.fullmatch(r'runbook: "(\S+)"', t3)
                            if mt and i3 == kids[0][0]:
                                seen[name] = mt.group(1)
                    if t2 == "labels:" and kids:
                        for i3, t3 in kids:
                            if i3 == kids[0][0] and re.fullmatch(r"severity: (page|warning|critical)", t3):
                                sev[name] = True
                    if re.fullmatch(r"labels: \{.*\bseverity: (page|warning|critical)\b.*\}", t2):
                        sev[name] = True
        if not seen:
            fail("alert-rules", "%s holds no alert" % rf)
        for name, rb in seen.items():
            if rb is None or not rb.startswith("RUNBOOK.md#"):
                fail("alert-rules", "alert %s has no runbook annotation of the form RUNBOOK.md#anchor" % name)
            elif rb[len("RUNBOOK.md#"):] not in anchors:
                fail("alert-rules", "alert %s runbook anchor %s has no matching ## heading in RUNBOOK.md" % (name, rb))
            elif name.lower() not in anchors:
                fail("alert-rules", "alert %s has no ## %s heading in RUNBOOK.md" % (name, name))
            elif rb[len("RUNBOOK.md#"):] != name.lower():
                fail("alert-rules", "alert %s links to %s, which is not its own heading (%s)" % (name, rb, name.lower()))
            if not sev.get(name):
                fail("alert-rules", "alert %s has no severity (page|warning|critical) under its own labels:" % name)
            if tsrc is not None and name not in undecl and name not in fired:
                fail("alert-rules", "alert %s has no firing case (a test with non-empty exp_alerts) in %s" % (name, os.path.basename(tf)))
            if tsrc is not None and name not in undecl and name not in quiet:
                fail("alert-rules", "alert %s has no quiet case (a test with exp_alerts: []) in %s" % (name, os.path.basename(tf)))

@rule("production-yaml")
def _():
    t = rd("production.yaml", "production-yaml")
    if t is None:
        return
    if not re.search(r"^  language: dotnet$", t, re.M) or not re.search(r"^  name: \S+$", t, re.M):
        fail("production-yaml", "service.language must be dotnet and carry a `  name:` line")
    ids = re.findall(r"^      ([a-z_]+): (tests/\S+?)::(\S+)$", t, re.M)
    if len(ids) < 10:
        fail("production-yaml", "only %d test ids parsed" % len(ids))
    keys = {k for k, _, _ in ids}
    cited = set()
    for k, f, name in ids:
        body = rd(f)
        if body is None or not re.search(r"\b%s\s*\(" % re.escape(name), body):
            fail("production-yaml", "%s -> %s::%s does not exist" % (k, f, name))
        elif cited_problem(body, name):
            fail("production-yaml", "%s -> %s::%s %s" % (k, f, name, cited_problem(body, name)))
        elif re.search(r"\bSkip\s*=|\bAssert\s*\.\s*Skip|\bSkip\s*\.\s*(If|Unless)|\[\s*(Fact|Theory)\w*\([^\]]*Skip", strip_cs_keep(body)):
            fail("production-yaml", "%s -> %s carries a Skip (Skip=, Assert.Skip): a test cited by production.yaml cannot be skipped" % (k, f))
    for f in walk("tests", ".cs"):
        if f.endswith("Harness.cs") or f == "tests/Svc.Tests/Support/UnitFiles.cs":
            continue
        first = (rd(f) or "").split("\n", 1)[0]
        m = re.fullmatch(r"// verifies: (units_ledger/[a-z_]+(?:, units_ledger/[a-z_]+)*)", first)
        if not m:
            fail("production-yaml", "%s does not open with a `// verifies: units_ledger/<clause>` header" % f); continue
        for c in m.group(1).split(", "):
            cited.add(c.split("/")[1])
            if c.split("/")[1] not in keys:
                fail("production-yaml", "%s cites undeclared clause %s" % (f, c))
    for k in sorted(keys - cited):
        fail("production-yaml", "clause %s is declared but no test header cites it" % k)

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

@rule("container-cleanup")
def _():
    gd = os.path.join(D, "gates")
    for f in sorted(os.listdir(gd)) if os.path.isdir(gd) else []:
        if f.endswith(".sh") and f != "unit-check.sh":
            for why in cleanup_problems(rd("gates/" + f, "container-cleanup") or ""):
                fail("container-cleanup", "gates/%s: %s" % (f, why))

@rule("gitignore")
def _():
    have = {l.strip() for l in (rd(".gitignore", "gitignore") or "").split("\n")}
    for p in ("bin/", "obj/", "TestResults/", "StrykerOutput/", ".cache/"):
        if p not in have:
            fail("gitignore", "%s is not ignored" % p)

def glob_re(g):
    out, i = "", 0
    while i < len(g):
        if g.startswith("**", i):
            out += ".*"; i += 2
        elif g[i] == "*":
            out += "[^/]*"; i += 1
        else:
            out += re.escape(g[i]); i += 1
    return re.compile(out + r"\Z")

SECRET = re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----|AKIA[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{36}|xox[abp]-[0-9A-Za-z-]{10,}")

@rule("secrets")
def _():
    for f in walk_all():
        if f.endswith("packages.lock.json"):
            continue
        try:
            if SECRET.search(open(os.path.join(D, f), encoding="utf-8", errors="ignore").read()):
                fail("secrets", "secret-looking material in %s" % f)
        except OSError:
            pass

@rule("manifest")
def _():
    if not MANIFEST:
        return
    mp = os.path.join(HERE, "module.json")
    if not os.path.isfile(mp):
        return fail("manifest", "module.json missing at the module root")
    try:
        m = json.loads(open(mp, encoding="utf-8").read())
    except ValueError as e:
        return fail("manifest", "module.json is not valid JSON: %s" % e)
    gc = os.path.join(D, "gates/unit-check.sh")
    me = os.path.join(HERE, "scripts/service-dotnet-check.sh")
    if os.path.isfile(me) and os.path.isfile(gc) and open(me, "rb").read() != open(gc, "rb").read():
        fail("manifest", "gates/unit-check.sh is not a byte copy of scripts/service-dotnet-check.sh")
    if (m.get("id"), m.get("unit_kind"), m.get("source")) != ("service-dotnet", "service", "template"):
        fail("manifest", "id/unit_kind/source must be service-dotnet/service/template")
    if m.get("unit") != {"kind": "service", "language": "dotnet"}:
        fail("manifest", "unit must be {kind: service, language: dotnet}")
    if set(m.get("slots", {})) != {"SERVICE"}:
        fail("manifest", "slots must be exactly SERVICE (every slot must be used in the template)")
    elif SLOT not in "".join(rd(f) or "" for f in ("production.yaml", "README.md")):
        fail("manifest", "the SERVICE slot is not used in the template")
    pl = m.get("placement", {})
    pats = [glob_re(g) for g in pl]
    for rel in walk_all():
        if not any(rx.match(rel) for rx in pats):
            fail("manifest", "template file %s matches no placement glob (the assembler would drop it)" % rel)
    if pl.get(".github/workflows/dotnet-unit.yml") != "root":
        fail("manifest", "the workflow must be placed at the root")
    for ex in ("**/bin/**", "**/obj/**", "**/.cache/**"):
        if ex not in m.get("exclude", []):
            fail("manifest", "exclude lacks %s" % ex)

if REPIN:
    cur = current_pins()
    if None in cur.values():
        print("repin: missing pinned file(s): %s" % [f for f, v in cur.items() if v is None]); sys.exit(1)
    for f in PIN_FILES:
        if PINS.get(f) != cur[f]:
            print("%s %s -> %s" % (f, (PINS.get(f) or "(none)")[:12], cur[f][:12]))
    if cur == PINS:
        print("repin: no pin changed")
    else:
        src = open(SELF, encoding="utf-8").read()
        block = "# BEGIN " + "PINS\nPINS = {\n" + "".join('    "%s": "%s",\n' % (f, cur[f]) for f in PIN_FILES) + "}\n# END " + "PINS"
        new = re.sub(r"# BEGIN " + "PINS\n.*?# END " + "PINS", lambda _m: block, src, count=1, flags=re.S)
        with open(SELF, "w", encoding="utf-8") as fh:
            fh.write(new)
        print("repin: %s rewritten" % SELF)
    sys.exit(0)

names = [ONLY] if ONLY else list(RULES)
if ONLY and ONLY not in RULES:
    print("service-dotnet-check: unknown rule %s" % ONLY); sys.exit(2)
for n in names:
    try:
        RULES[n]()
    except Exception as e:  # a rule that crashes is a failure, never a pass
        fail(n, "the rule crashed: %r" % e)
for f in FAILS:
    print(f)
if FAILS:
    print("service-dotnet-check: FAIL %d" % len(FAILS)); sys.exit(1)
print("service-dotnet-check: ok")
PYCHECK
