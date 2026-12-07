#!/usr/bin/env bash
# service-dotnet-check.sh [--manifest] [--only RULE] [unit-dir]: hermetic static check of the .NET service
# template (bash + python3 stdlib, no SDK, no docker, no network, about a second). Default dir: the module's
# template/, or the unit itself when shipped as gates/unit-check.sh. Prints `FAIL <rule>: <why>` per violation
# and `service-dotnet-check: ok|FAIL n`.
#
# DESIGN: the check DISCOVERS and ALLOWLISTS, it does not look at a hard-coded list and deny patterns. Every
# build-affecting file in the tree is found by walking it and the set must EQUAL a pinned list with a role per
# file; every project, props file, editorconfig, Makefile variable, Dockerfile instruction, `dotnet` command line
# (parsed into argv and matched exactly) and workflow key is an allowlist, so an unknown thing is a failure.
#
# RULES
#   files            the discovered MSBuild-relevant file set == the pinned set (a nested Directory.Build.props, a
#                    root .targets/.rsp, a nested .editorconfig, a new csproj all fail until the list is extended)
#   global-json      exact SDK pin, rollForward disable, no prerelease
#   nuget-config     one https source (nuget.org), cleared, package source mapping, nothing else
#   central-packages Directory.Packages.props: central + transitive pinning, exact versions, no Condition
#   build-props      Directory.Build.props: exactly the pinned properties and items, no Import/Target/Condition
#   editorconfig     each .editorconfig line is allowlisted (sections, keys, the few switched-off rules)
#   project-props    EVERY csproj found: element/property/item/attribute allowlists, Include values split on `;`,
#                    normalised, no wildcards or paths leaving the unit, no Condition/Import/Target/UsingTask/Choose
#   zones            the zone graph computed from ALL references (Core -> none, Orchestration -> Core, Shell -> both),
#                    InternalsVisibleTo only for the test project, a boundary test exists
#   zone-sources     core / orchestration sources (comments and strings stripped): no ambient I/O, clock, env, reflection
#   suppressions     #pragma / SuppressMessage (any spelling) / #nullable / other directives / NoWarn: allowlist only
#   env-one-place    environment and configuration access in exactly ONE file
#   lock-files       a lock per project; Direct entries == central versions; every entry has a contentHash and an
#                    exact resolved version; one version and hash per package across locks; dependents' lower bounds
#   config-keys      README config keys == ServiceConfig.Keys
#   image-digest     image.lock: pinned registry and repository, tag, sha256 digest; nothing else
#   dockerfile       instruction allowlist, FROM ${SDK_IMAGE}/${RUNTIME_IMAGE} only, runtime stage last, non-root USER
#   commands         every `dotnet` invocation in Makefile/unit.mk/Dockerfile/gates/workflow parsed into argv and
#                    matched EXACTLY against the pinned command list (any extra -p:/--property fails, any case)
#   makefile         variables allowlisted, targets and prerequisites, per-target commands, no failure swallowing
#   tools            dotnet-tools.json exact versions; stryker configs: key allowlist, thresholds, mutation level
#   banned-symbols   BannedSymbols.txt parsed per line: the required entries exist as ENTRIES (not in comments)
#   observability    metric and span manifests == the names in src/, both directions; endpoints; log methods
#   production-yaml  every test id names an existing file and method; every test file has a verifies header
#   gitignore        build output and caches are ignored
#   dockerignore     bin/obj (any depth), caches and .git stay out of the image build context
#   workflow         YAML parsed: pinned permissions, no job permissions, every uses pinned by SHA, no secrets, no
#                    continue-on-error/if false, run steps allowlisted, paths filter covers the pinned file set
#   secrets          no secret-looking material in the tree
#   manifest         (only with --manifest) module.json: id, unit, slots, placement covers every template file
#
# WHAT A TOKEN-LEVEL SOURCE CHECK CANNOT CATCH (stated, not hidden): code reached through interpolation holes
# ($"{...}") is blanked with the string; reflection through a string built at run time; a banned API called via a
# local alias of a type this check does not name; semantics (a rule written correctly but wrong). The compiler,
# BannedApiAnalyzers, the boundary test and the mutation threshold are the second line for those.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
manifest=0; only=""; dir=""; repin=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --manifest) manifest=1; shift ;;
    --repin) repin=1; shift ;;
    --only) [ "$#" -ge 2 ] || { echo "usage: service-dotnet-check.sh [--manifest] [--only RULE] [unit-dir]" >&2; exit 2; }; only="$2"; shift 2 ;;
    -*) echo "usage: service-dotnet-check.sh [--manifest] [--only RULE] [unit-dir]" >&2; exit 2 ;;
    *) dir="$1"; shift ;;
  esac
done
if [ -z "$dir" ]; then if [ -d "$here/template" ]; then dir="$here/template"; else dir="$here"; fi; fi
exec python3 -I -B - "$dir" "$here" "$manifest" "$only" "${BASH_SOURCE[0]}" "$repin" <<'PYCHECK'
import fnmatch, json, os, posixpath, re, shlex, sys, xml.etree.ElementTree as ET

D, HERE, MANIFEST, ONLY, SELF = sys.argv[1], sys.argv[2], sys.argv[3] == "1", sys.argv[4], sys.argv[5]
REPIN = sys.argv[6] == "1"
SLOT = "<" + "SERVICE" + ">"  # never written literally: the assembler substitutes it inside this file too
import hashlib, subprocess
FAILS = []
RULES = {}
SKIP_DIRS = {"bin", "obj", ".cache", "TestResults", "StrykerOutput", ".git"}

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
PIN_FILES = ["Makefile", "unit.mk", "Dockerfile", ".dockerignore", ".editorconfig", "tests/.editorconfig", "nuget.config", "global.json",
             "Directory.Build.props", "BannedSymbols.txt", "image.lock", ".config/dotnet-tools.json", "tests/Svc.Tests/stryker-core.json",
             "tests/Svc.Tests/stryker-orchestration.json", "gates/in-dotnet.sh", "gates/audit.sh", ".github/workflows/dotnet-unit.yml"]
# Files whose template content carries the service-name slot: the digest is taken with the service name put back to
# the slot token (normalised EXACTLY that, nothing wider). None of the pinned files carries it today.
PIN_SLOTTED = set()
INFRA_DIRS = {"gates": {"in-dotnet.sh", "audit.sh", "unit-check.sh"}}  # other workflows may exist beside ours
# BEGIN PINS
PINS = {
    "Makefile": "afe21e850092b582ec7d80546608c3a937116ece284011a6feb723a77c35e54e",
    "unit.mk": "eaa4eacb97240aba92d320f5c6a431b6af7e5ac989aad250b18c4e8cf7e6d59a",
    "Dockerfile": "bd7579a7b7037adb8aebc2468e413e121a7aef4a9f543b092018a80bfd197e73",
    ".dockerignore": "29ba4faa0f883946d25f5fa52eb54c80dfc494862258c0aa16a7e1285b2eee93",
    ".editorconfig": "6d3a75c1047f02579b8187c9fd3c8ff8a7d4e5d1436e87c0a3200089df66bd9c",
    "tests/.editorconfig": "9f4e477e97d3af431eec555496d59560c733bffa1bce86686eb396ab9a9480ee",
    "nuget.config": "cb93c65e28718aa9075fce221e9f9cea9e72d3fe1b30462383448a591f5b3aa1",
    "global.json": "1611fd8a78391a91ae11893b73f5eb4ab1ba64787a6d492d025a2ca5767de380",
    "Directory.Build.props": "89746b1c63c1968af9e5a8c68728b88050685871da231f76394855b9d1e095f5",
    "BannedSymbols.txt": "5f79954cde2c8d0e45f0609aa7104fb5f0b73d4a2f757c3142f1710d5197d7a3",
    "image.lock": "cef87df7a95a470d8e6ee0109548c2c5bc994341a12a407e2c025cba68b02194",
    ".config/dotnet-tools.json": "8fdaae41f6a50eb3df9ce205782b1498120061aee6a5854cd05d3c1a7923725f",
    "tests/Svc.Tests/stryker-core.json": "f40d20ab8d919372cad14408b01e9be36cfa2da15c3b996bd2d4b5c10dbc0fdb",
    "tests/Svc.Tests/stryker-orchestration.json": "d4e101025e32c1e5009460442d4661916b40e7074310e67a7f05ad5a1c0ec7c0",
    "gates/in-dotnet.sh": "ada184e91c5f8cefa25e039bacfb247971708ce7682b7aef4f43d15d1b1db676",
    "gates/audit.sh": "810ff940b3d4b3d606925c0c9ab8e4da28d0b25e63e8dd66ed53167299376fd7",
    ".github/workflows/dotnet-unit.yml": "5972fcdd214574e40313f21ef0ecdc223c7fc106d9f9ead20b3a144e05a265d3",
}
# END PINS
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
    """MSBuild auto-imports obj/<project>.*.props|targets: a TRACKED file under bin/ or obj/ is a build-config escape."""
    inside = subprocess.run(["git", "-C", D, "rev-parse", "--is-inside-work-tree"], capture_output=True, text=True).stdout.strip() == "true"
    if inside:
        tracked = subprocess.run(["git", "-C", D, "ls-files", "-z", "--", "."], capture_output=True, text=True).stdout.split("\0")
        files = [f for f in tracked if f]
    else:
        files = []
        for root, _d, fs in os.walk(D):
            files += [os.path.relpath(os.path.join(root, f), D).replace(os.sep, "/") for f in fs]
    for f in sorted(files):
        if {"bin", "obj"} & set(f.split("/")[:-1]):
            fail("build-output", "%s is a file under bin/ or obj/ (MSBuild imports obj/*.props and *.targets automatically): remove it" % f)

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
    if t is None or "GetReferencedAssemblies" not in t or "DoesNotContain" not in t:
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
            out.append("\n" * s.count("\n", i, j)); i = j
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

PRAGMA_OK = {("src/Svc.Shell/Platform/ServiceConfig.cs", "RS0030")}

@rule("suppressions")
def _():
    for f in all_cs():
        raw = rd(f) or ""
        if re.search(r"(?i)(//|/\*)\s*<\s*auto-?generated", raw):
            fail("suppressions", "%s carries an <auto-generated> header (Roslyn skips analyzers and nullable analysis there)" % f)
        if re.search(r"(?i)\.(g|generated|designer)\.cs$", f):
            fail("suppressions", "%s is a generated-code file name (*.g.cs, *.generated.cs, *.designer.cs are skipped by the analyzers)" % f)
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
    for f in walk("tests", ".cs"):
        if f.endswith("Harness.cs"):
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
        block = "# BEGIN PINS\nPINS = {\n" + "".join('    "%s": "%s",\n' % (f, cur[f]) for f in PIN_FILES) + "}\n# END PINS"
        new = re.sub(r"# BEGIN PINS\n.*?# END PINS", lambda _m: block, src, count=1, flags=re.S)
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
