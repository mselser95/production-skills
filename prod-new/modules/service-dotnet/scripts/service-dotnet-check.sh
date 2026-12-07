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
manifest=0; only=""; dir=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --manifest) manifest=1; shift ;;
    --only) [ "$#" -ge 2 ] || { echo "usage: service-dotnet-check.sh [--manifest] [--only RULE] [unit-dir]" >&2; exit 2; }; only="$2"; shift 2 ;;
    -*) echo "usage: service-dotnet-check.sh [--manifest] [--only RULE] [unit-dir]" >&2; exit 2 ;;
    *) dir="$1"; shift ;;
  esac
done
if [ -z "$dir" ]; then if [ -d "$here/template" ]; then dir="$here/template"; else dir="$here"; fi; fi
exec python3 -I -B - "$dir" "$here" "$manifest" "$only" <<'PYCHECK'
import fnmatch, json, os, posixpath, re, shlex, sys, xml.etree.ElementTree as ET

D, HERE, MANIFEST, ONLY = sys.argv[1], sys.argv[2], sys.argv[3] == "1", sys.argv[4]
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
PINNED = {"Directory.Build.props": "build-props", "Directory.Packages.props": "central-packages", "nuget.config": "nuget-config",
          "global.json": "global-json", ".editorconfig": "editorconfig", "tests/.editorconfig": "editorconfig",
          ".config/dotnet-tools.json": "tools", "tests/Svc.Tests/stryker-core.json": "tools",
          "tests/Svc.Tests/stryker-orchestration.json": "tools", "Svc.slnx": "zones", "BannedSymbols.txt": "banned-symbols"}
PINNED.update({c: "project-props" for c in CSPROJ})
PINNED.update({l: "lock-files" for l in LOCKS})
# Files that are not MSBuild inputs but must exist (and trigger CI when they change).
OTHER_REQUIRED = ["Makefile", "unit.mk", "Dockerfile", "image.lock", "production.yaml", "README.md", ".gitignore", ".dockerignore",
    "gates/in-dotnet.sh", "gates/audit.sh", "gates/unit-check.sh", "observability/spans.yaml", "observability/emitted-metrics.yaml",
    ".github/workflows/dotnet-unit.yml", "src/Svc.Shell/Platform/ServiceConfig.cs"]
TRIGGERS = [p for p in PINNED if not p.endswith("packages.lock.json")] + OTHER_REQUIRED + ["registries/x.yaml", "src/Svc.Core/Outcome.cs", "tests/Svc.Tests/Unit/ConfigTests.cs"]
MSBUILD_NAME = re.compile(r"(?i)(\.[a-z]*proj$|\.(props|targets|rsp|ruleset|globalconfig|slnx?|projitems|shproj|nuspec|sln)$|^directory\.(build|packages)\.|^nuget\.config$|^global\.json$|^\.editorconfig$|^\.globalconfig$|^stryker.*\.json$|^dotnet-tools\.json$|^packages\.lock\.json$|^bannedsymbols.*\.txt$|^msbuild.*\.rsp$)")

@rule("files")
def _():
    found = {f for f in walk_all() if MSBUILD_NAME.search(posixpath.basename(f)) or f.startswith(".config/")}
    for f in sorted(found - set(PINNED)):
        fail("files", "%s is outside the pinned build-file set (a nested/new MSBuild, editorconfig, props, targets, rsp, csproj or tool file must extend the pinned list and its rules first)" % f)
    for f in sorted(set(PINNED) - found):
        fail("files", "missing %s" % f)
    for f in OTHER_REQUIRED:
        if not os.path.isfile(os.path.join(D, f)):
            fail("files", "missing %s" % f)

def no_condition(root, rel, r):
    for e in root.iter():
        if any(k.lower() == "condition" for k in e.attrib):
            fail(r, "%s: element %s carries a Condition" % (rel, e.tag))

@rule("global-json")
def _():
    j = js("global.json", "global-json")
    if j is None:
        return
    s = j.get("sdk") if isinstance(j, dict) else None
    if set(j) != {"sdk"} or not isinstance(s, dict) or set(s) != {"version", "rollForward", "allowPrerelease"}:
        return fail("global-json", "global.json must be exactly {sdk:{version,rollForward,allowPrerelease}}")
    if not isinstance(s["version"], str) or not re.fullmatch(r"\d+\.\d+\.\d{3}", s["version"]):
        fail("global-json", "sdk.version is not an exact SDK version (e.g. 10.0.404)")
    if s["rollForward"] != "disable":
        fail("global-json", "rollForward is not disable")
    if s["allowPrerelease"] is not False:
        fail("global-json", "allowPrerelease is not false")

@rule("nuget-config")
def _():
    r = xml("nuget.config", "nuget-config")
    if r is None:
        return
    if r.tag != "configuration" or [c.tag for c in r] != ["packageSources", "packageSourceMapping"]:
        return fail("nuget-config", "nuget.config must hold exactly packageSources and packageSourceMapping")
    srcs = list(r.find("packageSources"))
    if not srcs or srcs[0].tag != "clear":
        fail("nuget-config", "packageSources must start with <clear />")
    adds = [s for s in srcs if s.tag == "add"]
    if len(srcs) != 1 + len(adds) or len(adds) != 1:
        fail("nuget-config", "exactly one package source is allowed after <clear />")
    for a in adds:
        if set(a.attrib) - {"key", "value", "protocolVersion"} or a.get("key") != "nuget.org" or a.get("value") != "https://api.nuget.org/v3/index.json":
            fail("nuget-config", "the only source is nuget.org over https")
    m = list(r.find("packageSourceMapping"))
    if len(m) != 1 or m[0].get("key") != "nuget.org" or [(p.tag, p.get("pattern")) for p in m[0]] != [("package", "*")]:
        fail("nuget-config", "package source mapping must map * to nuget.org")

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

BUILD_REQ = {"TargetFramework": "net10.0", "Nullable": "enable", "ImplicitUsings": "enable", "TreatWarningsAsErrors": "true",
    "WarningsNotAsErrors": "NU1900", "AnalysisLevel": "latest-all", "AnalysisMode": "All", "EnableNETAnalyzers": "true",
    "EnforceCodeStyleInBuild": "true", "Deterministic": "true", "ContinuousIntegrationBuild": "true",
    "RestorePackagesWithLockFile": "true", "RestoreLockedMode": "true", "NuGetAudit": "true", "NuGetAuditMode": "all",
    "NuGetAuditLevel": "low", "SatelliteResourceLanguages": "en"}
ANALYZERS = ["Meziantou.Analyzer", "Microsoft.CodeAnalysis.BannedApiAnalyzers"]

@rule("build-props")
def _():
    root = xml("Directory.Build.props", "build-props")
    if root is None:
        return
    no_condition(root, "Directory.Build.props", "build-props")
    if root.tag != "Project" or root.attrib:
        fail("build-props", "Directory.Build.props must be a bare <Project>")
    got = {}
    for g in root:
        if g.tag not in ("PropertyGroup", "ItemGroup") or g.attrib:
            fail("build-props", "child %s of Directory.Build.props is outside the allowlist (no Import, Target, UsingTask, Choose, Sdk)" % g.tag)
            continue
        if g.tag == "PropertyGroup":
            for c in g:
                if c.tag in got or c.attrib or len(c):
                    fail("build-props", "property %s is repeated, has attributes or children" % c.tag)
                got[c.tag] = (c.text or "").strip()
    for k, v in BUILD_REQ.items():
        if got.get(k) != v:
            fail("build-props", "%s is %r, must be %r" % (k, got.get(k), v))
    for k in got:
        if k not in BUILD_REQ:
            fail("build-props", "property %s is outside the allowlist" % k)
    refs = [e for g in root.findall("ItemGroup") for e in g]
    pk = sorted(e.get("Include") for e in refs if e.tag == "PackageReference")
    if pk != ANALYZERS:
        fail("build-props", "the analyzer set must be %s, got %s" % (ANALYZERS, pk))
    for e in refs:
        if e.tag == "PackageReference" and (dict(e.attrib) != {"Include": e.get("Include"), "PrivateAssets": "all"} or len(e)):
            fail("build-props", "analyzer %s must be Include + PrivateAssets=all only" % e.get("Include"))
        elif e.tag == "AdditionalFiles":
            if dict(e.attrib) != {"Include": "$(MSBuildThisFileDirectory)BannedSymbols.txt"}:
                fail("build-props", "AdditionalFiles must be exactly BannedSymbols.txt beside the props file")
        elif e.tag != "PackageReference":
            fail("build-props", "item %s is outside the allowlist" % e.tag)
    if not any(e.tag == "AdditionalFiles" for e in refs):
        fail("build-props", "BannedSymbols.txt is not wired as AdditionalFiles")

EC_HEADERS = {"[*]", "[*.{csproj,props,slnx,json,yml,yaml,config}]", "[Makefile]", "[*.cs]"}
EC_LINES = [re.compile(p) for p in (r"root = true", r"charset = utf-8", r"end_of_line = lf", r"insert_final_newline = true", r"indent_style = (space|tab)",
    r"indent_size = [24]", r"trim_trailing_whitespace = true", r"csharp_style_namespace_declarations = file_scoped:error",
    r"dotnet_style_qualification_for_field = false:error", r"csharp_style_var_(for_built_in_types|when_type_is_apparent|elsewhere) = true:error")]
EC_SEVERITY = {".editorconfig": {"CA1303", "CA2007", "MA0004"},
               "tests/.editorconfig": {"CA1515", "CA1707", "CA1861", "CA2234", "CA2000", "CA1822", "MA0002", "MA0006", "MA0023"}}

@rule("editorconfig")
def _():
    for rel, allowed in EC_SEVERITY.items():
        t = rd(rel, "editorconfig")
        if t is None:
            continue
        for n, ln in enumerate(t.split("\n"), 1):
            s = ln.strip()
            if not s or s.startswith("#"):
                continue
            m = re.fullmatch(r"dotnet_diagnostic\.([A-Z]+[0-9]+)\.severity = (\w+)", s)
            if m:
                if m.group(2) != "none" or m.group(1) not in allowed:
                    fail("editorconfig", "%s:%d: %s severity %s is not allowlisted" % (rel, n, m.group(1), m.group(2)))
            elif s.startswith("["):
                if s not in EC_HEADERS:
                    fail("editorconfig", "%s:%d: section %s is not allowlisted" % (rel, n, s))
            elif not any(p.fullmatch(s) for p in EC_LINES):
                fail("editorconfig", "%s:%d: %r is outside the allowlist (analyzer behaviour is not configurable here)" % (rel, n, s[:60]))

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

def strip_cs(s):
    """Blank comments and the CONTENT of string/char literals (newlines kept), leave code and directives."""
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
        elif re.match(r'[$@]*"""', s[i:i + 6]):
            st = s.index('"""', i); q = 3
            while s.startswith('"', st + q):
                q += 1
            j = s.find('"' * q, st + q)
            j = n if j < 0 else j + q
            out.append('""' + "\n" * s.count("\n", i, j)); i = j
        elif c == '"' or re.match(r'[$@]+"', s[i:i + 3]):
            verbatim = "@" in s[i:s.index('"', i)]
            st = s.index('"', i); j = st + 1
            while j < n:
                if verbatim and s.startswith('""', j):
                    j += 2
                elif not verbatim and s[j] == "\\":
                    j += 2
                elif s[j] == '"':
                    j += 1
                    break
                elif s[j] == "\n" and not verbatim:
                    break
                else:
                    j += 1
            out.append('""' + "\n" * s.count("\n", i, j)); i = j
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
        code = strip_cs(rd(f) or "")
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

IMAGE_PIN = {"SDK_IMAGE": r"mcr\.microsoft\.com/dotnet/sdk:10\.0@sha256:[0-9a-f]{64}",
             "RUNTIME_IMAGE": r"mcr\.microsoft\.com/dotnet/aspnet:10\.0-noble-chiseled@sha256:[0-9a-f]{64}"}

@rule("image-digest")
def _():
    t = rd("image.lock", "image-digest")
    im = {}
    for ln in (t or "").split("\n"):
        if ln.startswith("#") or not ln.strip():
            continue
        m = re.fullmatch(r"([A-Z_]+)=(\S+)", ln)
        if not m:
            fail("image-digest", "image.lock line %r is not KEY=value" % ln[:40]); continue
        if m.group(1) in im:
            fail("image-digest", "duplicate key %s" % m.group(1))
        im[m.group(1)] = m.group(2)
    if set(im) != set(IMAGE_PIN):
        fail("image-digest", "image.lock keys must be exactly SDK_IMAGE and RUNTIME_IMAGE, got %s" % sorted(im))
    for k, v in im.items():
        if k in IMAGE_PIN and not re.fullmatch(IMAGE_PIN[k], v):
            fail("image-digest", "%s is not the pinned registry/repository:tag@sha256:<digest> (mcr.microsoft.com/dotnet/%s)" % (k, "sdk:10.0" if k == "SDK_IMAGE" else "aspnet:10.0-noble-chiseled"))

DOCKER_OK = {"ARG", "FROM", "WORKDIR", "COPY", "RUN", "USER", "ENV", "EXPOSE", "STOPSIGNAL", "HEALTHCHECK", "ENTRYPOINT"}

@rule("dockerfile")
def _():
    t = rd("Dockerfile", "dockerfile")
    if t is None:
        return
    lines = [l.strip() for l in re.sub(r"\\\n", " ", t).split("\n") if l.strip() and not l.strip().startswith("#")]
    for l in lines:
        if l.split(None, 1)[0].upper() not in DOCKER_OK:
            fail("dockerfile", "instruction %r is outside the allowlist" % l.split(None, 1)[0])
    args = [l for l in lines if l.upper().startswith("ARG ")]
    if sorted(args) != ["ARG RUNTIME_IMAGE", "ARG SDK_IMAGE"]:
        fail("dockerfile", "the only ARGs are `ARG SDK_IMAGE` and `ARG RUNTIME_IMAGE`, with no default (an image replaced without the digest check): %s" % args)
    froms = [i for i, l in enumerate(lines) if l.upper().startswith("FROM ")]
    if len(froms) != 2 or not re.fullmatch(r"FROM \$\{SDK_IMAGE\}( AS build)?", lines[froms[0]]) or lines[froms[1]] != "FROM ${RUNTIME_IMAGE}":
        return fail("dockerfile", "FROM must be exactly the build stage from ${SDK_IMAGE} and the final runtime stage from ${RUNTIME_IMAGE}: %s" % [lines[i] for i in froms])
    if any(i < froms[0] and not lines[i].startswith("ARG ") for i in range(froms[0])):
        fail("dockerfile", "only ARG may precede the first FROM")
    run_stage = lines[froms[1] + 1:]
    users = [l for l in run_stage if l.upper().startswith("USER ")]
    if not users or any(not re.fullmatch(r"USER [1-9][0-9]{3,}", u) for u in users):
        fail("dockerfile", "every USER in the runtime stage must be a numeric non-root id (>= 1000); at least one is required: %s" % users)
    if any(l.upper().startswith("RUN ") for l in run_stage):
        fail("dockerfile", "the runtime stage runs nothing (no RUN after the final FROM)")
    for l in lines:
        if l.upper().startswith("RUN ") and not l.startswith("RUN dotnet "):
            fail("dockerfile", "RUN %r: the build stage only runs dotnet restore/publish" % l[4:40])
        if l.startswith("COPY ") and "--from=" in l and not l.startswith("COPY --from=build "):
            fail("dockerfile", "COPY --from must name the build stage only: %r" % l[:50])
        if l.startswith("ENV "):
            for kv in l[4:].split():
                if kv.split("=")[0] not in ("SVC_HOST", "SVC_PORT", "DOTNET_EnableDiagnostics"):
                    fail("dockerfile", "ENV %s is outside the allowlist" % kv.split("=")[0])
    ep = [l for l in lines if l.startswith("ENTRYPOINT")]
    if len(ep) != 1 or ep[0] != 'ENTRYPOINT ["dotnet", "Svc.Shell.dll"]':
        fail("dockerfile", "ENTRYPOINT must be the exec form of dotnet Svc.Shell.dll")
    if not [l for l in lines if l.startswith("HEALTHCHECK") and "--healthcheck" in l]:
        fail("dockerfile", "no HEALTHCHECK running the binary's --healthcheck mode")
    if "EXPOSE 8080" not in lines or "STOPSIGNAL SIGTERM" not in lines:
        fail("dockerfile", "EXPOSE 8080 and STOPSIGNAL SIGTERM are required")
    if not any(l.startswith("COPY --from=build ") for l in run_stage):
        fail("dockerfile", "the runtime stage does not copy from the build stage")

# Every dotnet command line the unit may contain, as argv after `dotnet`. Anything else (any -p:, /p:, --property,
# a missing flag, a different order, any case) is not in this list and fails.
D_RESTORE = ("restore", "Svc.slnx", "--locked-mode")
D_RELOCK = ("restore", "Svc.slnx", "-p:RestoreLockedMode=false", "--force-evaluate")
D_TOOL = ("tool", "restore")
D_STRY = [("tool", "run", "dotnet-stryker", "-f", "stryker-core.json"), ("tool", "run", "dotnet-stryker", "-f", "stryker-orchestration.json")]
D_FMT = ("format", "Svc.slnx", "--verify-no-changes", "--no-restore")
D_BUILD = ("build", "Svc.slnx", "-c", "Release", "--no-restore", "-warnaserror")
D_TEST = ("test", "Svc.slnx", "-c", "Release", "--no-build", "--no-restore")
D_ARCH = ("test", "tests/Svc.Tests/Svc.Tests.csproj", "-c", "Release", "--no-build", "--no-restore", "--filter", "FullyQualifiedName~Svc.Tests.Architecture")
D_AUDIT = ("list", "Svc.slnx", "package", "--vulnerable", "--include-transitive")
D_IMG_RESTORE = ("restore", "src/Svc.Shell/Svc.Shell.csproj", "--locked-mode")
D_IMG_PUBLISH = ("publish", "src/Svc.Shell/Svc.Shell.csproj", "-c", "Release", "--no-restore", "-o", "/out")
D_RUN = [("Svc.Shell.dll",), ("Svc.Shell.dll", "--healthcheck")]
D_ALLOWED = {D_RESTORE, D_TOOL, D_FMT, D_BUILD, D_TEST, D_ARCH, D_AUDIT, D_IMG_RESTORE, D_IMG_PUBLISH, *D_STRY, *D_RUN}
EXPECT = {"restore": [D_RESTORE, D_TOOL], "format": [D_FMT], "build": [D_BUILD], "test": [D_TEST], "test-architecture": [D_ARCH],
          "mutate": D_STRY, "relock": [D_RELOCK], "audit": [], "image": [], "preflight": []}

def dotnet_calls(rel, text):
    """Yield (make-target-or-None, argv, line) for every `dotnet` invocation in a build file."""
    text = re.sub(r"\\\n", " ", text)
    target = None
    for line in text.split("\n"):
        st = line.strip()
        if not st or st.startswith("#"):
            continue
        if rel in ("Makefile", "unit.mk"):
            m = re.match(r"^([A-Za-z][A-Za-z0-9_-]*):(?!=)", line)
            if m:
                target = m.group(1)
            if line.startswith("\t"):
                st = re.sub(r"^[@+-]+", "", st).strip()
            st = st.replace("$(SLN)", "Svc.slnx")
        if rel == "Dockerfile" and st.upper().startswith(("ENTRYPOINT", "HEALTHCHECK", "CMD")):
            st = re.sub(r'[\[\],]', " ", st)
        for seg in re.split(r"&&|\|\||;|\||\$\(|\)|`|'|\{|\}", st):
            seg = seg.strip()
            if re.match(r"(echo|printf)\b", seg):
                continue
            m = re.search(r"(?:^|\s)dotnet(?:\s+(.*))?$", seg)
            if not m:
                continue
            try:
                argv = shlex.split(m.group(1) or "")
            except ValueError:
                argv = ["<unparseable>"]
            argv = tuple(a for a in argv if not re.fullmatch(r"\d?>&?\d?", a))
            yield target, argv, line.strip()

def build_files():
    fs = ["Makefile", "unit.mk", "Dockerfile", ".github/workflows/dotnet-unit.yml"] + [f for f in walk_all() if f.startswith("gates/") and f.endswith(".sh") and f != "gates/unit-check.sh"]
    return [f for f in fs if os.path.isfile(os.path.join(D, f))]

@rule("commands")
def _():
    for rel in build_files():
        for target, argv, line in dotnet_calls(rel, rd(rel) or ""):
            if argv == D_RELOCK:
                if target != "relock":
                    fail("commands", "%s: the unlocked restore runs outside the relock target: %s" % (rel, line[:70]))
            elif argv not in D_ALLOWED:
                fail("commands", "%s: `dotnet %s` is not a pinned command line (flags are an exact allowlist: no -p:/--property, no extra flag)" % (rel, " ".join(argv)[:90]))
    g = rd("gates/in-dotnet.sh") or ""
    if re.search(r"-p:|/p:|--property|RestoreLockedMode", g):
        fail("commands", "gates/in-dotnet.sh passes an MSBuild property")

MAKE_VARS = {"SHELL", "UNIT_DIR", "IN", "SLN", "IMAGE", ".DEFAULT_GOAL"}

@rule("makefile")
def _():
    mk, um = rd("Makefile", "makefile"), rd("unit.mk", "makefile")
    if mk is None or um is None:
        return
    tg, cur, sln, inn = {}, None, [], []
    for ln in re.sub(r"\\\n", " ", mk + "\n" + um).split("\n"):
        if ln.startswith("\t"):
            if cur is not None:
                tg[cur]["rec"].append(ln[1:])
            continue
        s = ln.strip()
        if not s or s.startswith("#"):
            continue
        va = re.match(r"^([A-Za-z_.][A-Za-z0-9_.]*)\s*(:=|\?=|=|\+=|::=)\s*(.*)$", ln)
        if va:
            if va.group(1) not in MAKE_VARS:
                fail("makefile", "variable %s is outside the allowlist" % va.group(1))
            if va.group(1) == "SLN":
                sln.append(va.group(3).strip())
            if va.group(1) == "IN":
                inn.append(va.group(3).strip())
            cur = None
            continue
        m = re.match(r"^([A-Za-z][A-Za-z0-9_-]*):\s*(.*)$", ln)
        if m:
            cur = m.group(1)
            tg[cur] = {"pre": m.group(2).split("#")[0].split(), "rec": []}
        elif re.match(r"^\.(PHONY|NOTPARALLEL):", ln) or re.match(r"^include\s+\$\(UNIT_DIR\)unit\.mk$", s):
            cur = None
        else:
            fail("makefile", "line %r is outside the allowlist (no override, export, ifeq, define, eval, other include)" % s[:50])
    if sln != ["Svc.slnx"]:
        fail("makefile", "SLN must be defined exactly once as Svc.slnx (it is substituted into the pinned commands): %s" % sln)
    if inn != ["$(UNIT_DIR)gates/in-dotnet.sh"]:
        fail("makefile", "IN must be defined exactly once as the pinned gates/in-dotnet.sh: %s" % inn)
    need = {"check-fast": {"preflight", "restore", "format", "build", "test"}, "verify": {"check-fast", "verify-lanes"},
            "verify-lanes": {"restore", "build", "test-architecture", "mutate", "audit"}}
    for k, pre in need.items():
        if k not in tg:
            fail("makefile", "target %s missing" % k); continue
        if set(tg[k]["pre"]) != pre:
            fail("makefile", "%s must depend on exactly %s, has %s" % (k, sorted(pre), tg[k]["pre"]))
    for k, v in tg.items():
        for r in v["rec"]:
            if re.match(r"^\s*[@+]*-", r) or "||" in r or re.search(r";\s*(true|:)\s*$", r):
                fail("makefile", "target %s swallows a failure (leading -, ||, ; true): %r" % (k, r[:60]))
        if k in EXPECT:
            calls = [argv for _t, argv, _l in dotnet_calls("unit.mk", "\n".join([k + ":"] + ["\t" + r for r in v["rec"]]))]
            if calls != EXPECT[k]:
                fail("makefile", "target %s runs dotnet %s, expected %s" % (k, calls, EXPECT[k]))
    for k, f in (("audit", "gates/audit.sh"), ("preflight", "gates/unit-check.sh")):
        if k not in tg or not any(f in r for r in tg[k]["rec"]):
            fail("makefile", "target %s does not run %s" % (k, f))
    for k in ("restore", "format", "build", "test", "test-architecture", "mutate", "audit", "relock"):
        if k in tg and not all(r.startswith("$(IN) ") or r.startswith("@echo") for r in tg[k]["rec"]):
            fail("makefile", "target %s has a recipe line outside gates/in-dotnet.sh" % k)
    if "image" in tg and not any("--build-arg SDK_IMAGE=\"$$(sed -n 's/^SDK_IMAGE=//p' image.lock)\"" in r and "--build-arg RUNTIME_IMAGE=\"$$(sed -n 's/^RUNTIME_IMAGE=//p' image.lock)\"" in r for r in tg["image"]["rec"]):
        fail("makefile", "image target must take both images from image.lock")

TOOLS_KEYS = {"project", "test-projects", "reporters", "thresholds", "concurrency", "mutation-level"}
STRYKER_BREAK_MIN = 75

@rule("tools")
def _():
    j = js(".config/dotnet-tools.json", "tools")
    if isinstance(j, dict):
        tools = j.get("tools")
        if set(j) != {"version", "isRoot", "tools"} or not isinstance(tools, dict) or set(tools) != {"dotnet-stryker"}:
            fail("tools", "dotnet-tools.json must be {version,isRoot,tools} with exactly dotnet-stryker")
        else:
            for n, e in tools.items():
                if not isinstance(e, dict) or set(e) != {"version", "commands", "rollForward"} or not EXACT.fullmatch(str(e.get("version", ""))) or e.get("rollForward") is not False:
                    fail("tools", "tool %s needs an exact version, commands and rollForward false" % n)
    for z in ("core", "orchestration"):
        s = js("tests/Svc.Tests/stryker-%s.json" % z, "tools")
        c = s.get("stryker-config") if isinstance(s, dict) else None
        if not isinstance(s, dict) or set(s) != {"stryker-config"} or not isinstance(c, dict):
            fail("tools", "stryker-%s.json must be exactly {stryker-config: {...}}" % z); continue
        for k in sorted(set(c) - TOOLS_KEYS):
            fail("tools", "stryker-%s.json key %s is outside the allowlist (no since, mutate, ignore-*, test-case-filter, ...)" % (z, k))
        if c.get("mutation-level") != "Standard":
            fail("tools", "stryker-%s.json mutation-level must be Standard, got %r" % (z, c.get("mutation-level")))
        th = c.get("thresholds")
        if not isinstance(th, dict) or set(th) != {"high", "low", "break"} or not all(isinstance(v, int) for v in th.values()):
            fail("tools", "stryker-%s.json thresholds must be {high, low, break} integers" % z)
        elif th["break"] < STRYKER_BREAK_MIN or not (th["break"] <= th["low"] <= th["high"] <= 100):
            fail("tools", "stryker-%s.json break threshold %r is below the pinned %d (or the thresholds are not ordered)" % (z, th["break"], STRYKER_BREAK_MIN))
        if c.get("project") != "Svc.%s.csproj" % z.capitalize() or c.get("test-projects") != ["Svc.Tests.csproj"]:
            fail("tools", "stryker-%s.json must mutate Svc.%s.csproj against Svc.Tests.csproj only" % (z, z.capitalize()))
        if not isinstance(c.get("concurrency"), int) or not 1 <= c["concurrency"] <= 4 or not isinstance(c.get("reporters"), list) or not set(c["reporters"]) <= {"progress", "json", "cleartext"}:
            fail("tools", "stryker-%s.json concurrency/reporters are outside the allowlist" % z)

BANNED_REQ = ["M:System.DateTime.get_Now()", "M:System.DateTime.get_UtcNow()", "M:System.DateTimeOffset.get_Now()", "M:System.DateTimeOffset.get_UtcNow()",
              "T:System.Random", "M:System.Guid.NewGuid()", "M:System.Environment.GetEnvironmentVariable(System.String)", "M:System.Environment.GetEnvironmentVariables()"]

@rule("banned-symbols")
def _():
    t = rd("BannedSymbols.txt", "banned-symbols")
    if t is None:
        return
    entries = []
    for ln in t.split("\n"):
        s = ln.strip()
        if not s or s.startswith("//"):
            continue
        entries.append(s.split(";", 1)[0].strip())
    for r in BANNED_REQ:
        if r not in entries:
            fail("banned-symbols", "%s is not an ENTRY of BannedSymbols.txt (a comment does not ban anything)" % r)
    for e in entries:
        if e not in BANNED_REQ:
            fail("banned-symbols", "entry %s is not in the pinned list (extend the list in the check with it)" % e)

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
    if not re.search(r"^  language: dotnet$", t, re.M) or "<SERVICE>" not in t:
        fail("production-yaml", "service.language must be dotnet and name the <SERVICE> slot")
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

@rule("dockerignore")
def _():
    have = {l.strip() for l in (rd(".dockerignore", "dockerignore") or "").split("\n")}
    for p in ("**/bin/", "**/obj/", ".cache/", ".git/"):
        if p not in have:
            fail("dockerignore", "%s is not excluded from the image build context (a bare obj/ matches the root only)" % p)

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

def yaml_load(text):
    lines = []
    for raw in text.split("\n"):
        if raw.strip() and not raw.lstrip().startswith("#"):
            lines.append([len(raw) - len(raw.lstrip(" ")), raw.strip()])
    def scalar(v):
        v = v.strip()
        if v[:1] in "\"'":
            end = v.find(v[0], 1)
            if end < 0:
                raise ValueError("unterminated quote")
            return v[1:end]
        v = re.split(r"\s#", v, maxsplit=1)[0].strip()
        if v.startswith("[") and v.endswith("]"):
            return [scalar(x) for x in v[1:-1].split(",") if x.strip()]
        return v
    pos = [0]
    def parse(indent):
        if lines[pos[0]][1].startswith("- "):
            res = []
            while pos[0] < len(lines) and lines[pos[0]][0] == indent and lines[pos[0]][1].startswith("- "):
                content = lines[pos[0]][1][2:]
                if re.match(r"^[^\s\"'\[:][^:]*:(\s|$)", content):
                    lines[pos[0]] = [indent + 2, content]
                    res.append(parse(indent + 2))
                else:
                    res.append(scalar(content)); pos[0] += 1
            return res
        res = {}
        while pos[0] < len(lines) and lines[pos[0]][0] == indent and not lines[pos[0]][1].startswith("- "):
            m = re.match(r"^([^\s\"':][^:]*?):(?:\s+(.*))?$", lines[pos[0]][1])
            if not m:
                raise ValueError("unparsed line %r" % lines[pos[0]][1][:40])
            key, val = m.group(1), m.group(2)
            if key in res:
                raise ValueError("duplicate key %s" % key)
            pos[0] += 1
            if val is None or val == "":
                nxt = lines[pos[0]] if pos[0] < len(lines) else None
                if nxt and (nxt[0] > indent or (nxt[0] == indent and nxt[1].startswith("- "))):
                    res[key] = parse(nxt[0])
                else:
                    res[key] = None
            elif val in ("|", ">", "|-", ">-"):
                buf = []
                while pos[0] < len(lines) and lines[pos[0]][0] > indent:
                    buf.append(lines[pos[0]][1]); pos[0] += 1
                res[key] = "\n".join(buf)
            else:
                res[key] = scalar(val)
        return res
    if not lines:
        raise ValueError("empty")
    out = parse(lines[0][0])
    if pos[0] != len(lines):
        raise ValueError("trailing content at %r" % lines[pos[0]][1][:40])
    return out

def walk_yaml(v, path=()):
    if isinstance(v, dict):
        for k, x in v.items():
            yield path + (k,), x
            yield from walk_yaml(x, path + (k,))
    elif isinstance(v, list):
        for x in v:
            yield from walk_yaml(x, path)

GUARD_OK = [r'if \[ -n "\$UNIT_DIR" \] && \[ "\$UNIT_DIR" != "\." \]; then echo "unit=true" >> "\$GITHUB_OUTPUT"',
            r'elif \[ -f Svc\.slnx \] && \[ -f image\.lock \]; then echo "unit=true" >> "\$GITHUB_OUTPUT"',
            r'else echo "unit=false" >> "\$GITHUB_OUTPUT"; fi']
RUN_OK = {"make check-fast", "make verify-lanes", "make audit"}

@rule("workflow")
def _():
    t = rd(".github/workflows/dotnet-unit.yml", "workflow")
    if t is None:
        return
    try:
        y = yaml_load(t)
    except (ValueError, IndexError) as e:
        return fail("workflow", "the workflow does not parse in the supported YAML subset: %s" % e)
    if not isinstance(y, dict) or y.get("name") != "dotnet-unit" or not isinstance(y.get("jobs"), dict):
        return fail("workflow", "the workflow has no name/jobs")
    if y.get("permissions") != {"contents": "read"}:
        fail("workflow", "top-level permissions must be exactly {contents: read}")
    for jn, job in y["jobs"].items():
        if not isinstance(job, dict) or "permissions" in job:
            fail("workflow", "job %s declares permissions (only the pinned top-level map is allowed)" % jn)
    for jn in ("check-fast", "verify", "nightly"):
        if jn not in y["jobs"]:
            fail("workflow", "job %s is missing" % jn)
    stripped = "\n".join(l for l in t.split("\n") if not l.lstrip().startswith("#"))
    if re.search(r"(?i)secrets\s*(\.|\[|:)|pull_request_target|workflow_run", stripped):
        fail("workflow", "the workflow reads secrets (any spelling) or runs on pull_request_target/workflow_run")
    for path, val in walk_yaml(y):
        key = path[-1]
        if key == "uses" and not (isinstance(val, str) and re.fullmatch(r"[\w./-]+@[0-9a-f]{40}", val)):
            fail("workflow", "uses %r is not pinned by a 40-hex commit SHA" % val)
        if key == "continue-on-error":
            fail("workflow", "continue-on-error is refused")
        if key == "if" and isinstance(val, str) and re.sub(r"[\s${}'\"]", "", val).lower() in ("false", "0"):
            fail("workflow", "an `if` that is always false disables a step or job")
        if key == "run" and len(path) >= 2 and path[-2] == "defaults":
            if val != {"working-directory": "${{ inputs.working-directory || '.' }}"}:
                fail("workflow", "defaults.run must only set the working directory")
        elif key == "run":
            if not isinstance(val, str):
                fail("workflow", "a run step is not a string")
            elif val.strip() not in RUN_OK:
                lines = [l.strip() for l in val.split("\n") if l.strip()]
                if not (lines and all(any(re.fullmatch(p, l) for p in GUARD_OK) for l in lines)):
                    fail("workflow", "run step %r is not an allowlisted make command or the pinned guard" % val[:50])
    on = y.get("on")
    for ev in ("pull_request", "push"):
        sec = on.get(ev) if isinstance(on, dict) else None
        paths = sec.get("paths") if isinstance(sec, dict) else None
        if not isinstance(paths, list):
            fail("workflow", "on.%s.paths is missing" % ev); continue
        rx = [glob_re(g) for g in paths]
        for f in TRIGGERS:
            if not any(r.match(f) for r in rx):
                fail("workflow", "on.%s.paths does not cover %s (a change there would skip CI)" % (ev, f))
    if "NuGet" not in t or "packages.lock.json" not in t or "actions/cache@" not in t:
        fail("workflow", "no NuGet package cache keyed by the lock files")
    runs = {jn: [s.get("run") for s in job.get("steps", []) if isinstance(s, dict) and s.get("run") in RUN_OK] for jn, job in y["jobs"].items() if isinstance(job, dict)}
    if runs.get("verify") != ["make verify-lanes"] or runs.get("check-fast") != ["make check-fast"]:
        fail("workflow", "check-fast must run `make check-fast` and verify `make verify-lanes` (verify must not repeat check-fast)")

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
    elif "<SERVICE>" not in "".join(rd(f) or "" for f in ("production.yaml", "README.md")):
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
