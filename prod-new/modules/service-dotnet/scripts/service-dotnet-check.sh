#!/usr/bin/env bash
# service-dotnet-check.sh [--manifest] [--only RULE] [unit-dir]: hermetic static check of the .NET service
# template (bash + python3, no SDK, no docker, no network, about a second). Default dir: the module's
# template/, or the unit itself when shipped as gates/unit-check.sh. Prints `FAIL <rule>: <why>` per
# violation and `service-dotnet-check: ok|FAIL n`. Every rule PARSES (XML, JSON, the Dockerfile, the
# Makefile, the C# source text) and every allowlist fails closed: an unknown property, key, package source,
# severity or suppression is a violation, never a pass.
#
# RULES
#   files            every required file exists
#   global-json      the SDK is pinned to an exact version, rollForward disable, no prerelease
#   nuget-config     one https source (nuget.org), cleared first, package source mapping on, nothing else
#   central-packages Directory.Packages.props: central management + transitive pinning, exact versions only
#   build-props      Directory.Build.props: nullable, warnings as errors, latest-all analysis, deterministic,
#                    lock files + locked restore + audit; the required analyzers
#   project-props    every csproj: SDK, property and item allowlists; no Version/VersionOverride on a reference
#   zones            core references nothing; orchestration references core only; shell may see both
#   zone-sources     core and orchestration sources use no ambient I/O (net, io, clock, env, console, web)
#   lock-files       packages.lock.json beside every csproj: contentHash on every entry, direct set == the
#                    csproj + build-props references, resolved == the central version
#   suppressions     #pragma / SuppressMessage / NoWarn / analyzer severity: allowlist only
#   env-one-place    the process environment and IConfiguration are read in Platform/ServiceConfig.cs only
#   config-keys      README config keys == ServiceConfig.Keys
#   image-digest     image.lock: SDK_IMAGE and RUNTIME_IMAGE pinned by sha256 digest, nothing else
#   dockerfile       two FROM stages from the lock ARGs, locked restore, non-root numeric USER, exec ENTRYPOINT
#   makefile         check-fast / verify / test targets, their prerequisites and their flags
#   tools            dotnet-tools.json exact versions, stryker present; stryker configs hold a break threshold
#   observability    metric and span manifests == the names in src/, both directions
#   production-yaml  every test id names an existing file and method; every test file has a verifies header
#   gitignore        build output and caches are ignored
#   dockerignore     build output, caches and .git stay out of the image build context
#   workflow         the CI workflow exists, actions pinned by commit SHA, no secrets
#   secrets          no secret-looking material in the tree
#   manifest         (only with --manifest) module.json: id, unit, slots, placement covers every template file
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
import fnmatch, json, os, re, sys, xml.etree.ElementTree as ET

D, HERE, MANIFEST, ONLY = sys.argv[1], sys.argv[2], sys.argv[3] == "1", sys.argv[4]
FAILS = []
RULES = {}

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
    except OSError:
        if r:
            fail(r, "missing or unreadable %s" % rel)
        return None

def walk(sub, ext):
    out = []
    for root, dirs, files in os.walk(os.path.join(D, sub)):
        dirs[:] = [x for x in dirs if x not in ("bin", "obj", ".cache", "TestResults", "StrykerOutput")]
        out += [os.path.relpath(os.path.join(root, f), D) for f in files if f.endswith(ext)]
    return sorted(out)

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
REQUIRED = CSPROJ + ["global.json", "nuget.config", "Directory.Build.props", "Directory.Packages.props", "BannedSymbols.txt",
    ".editorconfig", "tests/.editorconfig", ".dockerignore", "Svc.slnx", "Makefile", "unit.mk", "Dockerfile", "image.lock", "production.yaml",
    "README.md", ".gitignore", ".config/dotnet-tools.json", "gates/in-dotnet.sh", "gates/audit.sh", "gates/unit-check.sh",
    "observability/spans.yaml", "observability/emitted-metrics.yaml", ".github/workflows/dotnet-unit.yml",
    "tests/Svc.Tests/stryker-core.json", "tests/Svc.Tests/stryker-orchestration.json", "src/Svc.Shell/Platform/ServiceConfig.cs"]

@rule("files")
def _():
    for f in REQUIRED:
        if not os.path.isfile(os.path.join(D, f)):
            fail("files", "missing %s" % f)
    names = set(os.listdir(D)) if os.path.isdir(D) else set()
    for f in (".globalconfig", "NuGet.Config", "NuGet.config", "nuget.config.user", ".env", ".nuget"):
        if f in names:
            fail("files", "%s is present (a second source of settings)" % f)
    for r_, ds, fs in os.walk(D):
        ds[:] = [x for x in ds if x not in ("bin", "obj", ".cache")]
        for f in fs:
            if f.lower() == ".globalconfig" or (f.lower() == "nuget.config" and os.path.relpath(r_, D) != "."):  # a nested one overrides the root
                fail("files", "unexpected %s" % os.path.relpath(os.path.join(r_, f), D))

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

def props(rel, r):
    root = xml(rel, r)
    if root is None:
        return None
    return root

@rule("central-packages")
def _():
    root = props("Directory.Packages.props", "central-packages")
    if root is None:
        return
    pg = {c.tag: (c.text or "").strip() for g in root.findall("PropertyGroup") for c in g}
    for k in ("ManagePackageVersionsCentrally", "CentralPackageTransitivePinningEnabled"):
        if pg.get(k) != "true":
            fail("central-packages", "%s is not true" % k)
    if set(pg) - {"ManagePackageVersionsCentrally", "CentralPackageTransitivePinningEnabled"}:
        fail("central-packages", "unexpected property %s" % sorted(set(pg) - {"ManagePackageVersionsCentrally", "CentralPackageTransitivePinningEnabled"}))
    vs = [e for g in root.findall("ItemGroup") for e in g]
    if len(vs) < 6:
        fail("central-packages", "only %d package versions (an unparsed list proves nothing)" % len(vs))
    names = [e.get("Include") for e in vs]
    if len(names) != len(set(names)):
        fail("central-packages", "a package is versioned twice")
    for e in vs:
        if e.tag != "PackageVersion" or set(e.attrib) != {"Include", "Version"} or not EXACT.fullmatch(e.get("Version", "")):
            fail("central-packages", "%s is not an exact PackageVersion (no ranges, wildcards, prerelease, conditions)" % e.get("Include"))
    if [c.tag for c in root if c.tag not in ("PropertyGroup", "ItemGroup")]:
        fail("central-packages", "only PropertyGroup and ItemGroup are allowed")

BUILD_REQ = {"TargetFramework": "net10.0", "Nullable": "enable", "ImplicitUsings": "enable", "TreatWarningsAsErrors": "true",
    "WarningsNotAsErrors": "NU1900", "AnalysisLevel": "latest-all", "AnalysisMode": "All", "EnableNETAnalyzers": "true",
    "EnforceCodeStyleInBuild": "true", "Deterministic": "true", "ContinuousIntegrationBuild": "true",
    "RestorePackagesWithLockFile": "true", "RestoreLockedMode": "true", "NuGetAudit": "true", "NuGetAuditMode": "all",
    "NuGetAuditLevel": "low", "SatelliteResourceLanguages": "en"}

@rule("build-props")
def _():
    root = props("Directory.Build.props", "build-props")
    if root is None:
        return
    pgs = root.findall("PropertyGroup")
    got = {}
    for g in pgs:
        if g.attrib:
            fail("build-props", "a conditional PropertyGroup is not allowed")
        for c in g:
            if c.tag in got or c.attrib:
                fail("build-props", "property %s is repeated or conditional" % c.tag)
            got[c.tag] = (c.text or "").strip()
    for k, v in BUILD_REQ.items():
        if got.get(k) != v:
            fail("build-props", "%s is %r, must be %r" % (k, got.get(k), v))
    for k in got:
        if k not in BUILD_REQ:
            fail("build-props", "property %s is outside the allowlist" % k)
    refs = [e for g in root.findall("ItemGroup") for e in g]
    pk = sorted(e.get("Include") for e in refs if e.tag == "PackageReference")
    if pk != ["Meziantou.Analyzer", "Microsoft.CodeAnalysis.BannedApiAnalyzers"]:
        fail("build-props", "the analyzer set must be Meziantou.Analyzer + BannedApiAnalyzers, got %s" % pk)
    for e in refs:
        if e.tag == "PackageReference" and (e.get("PrivateAssets") != "all" or "Version" in e.attrib):
            fail("build-props", "analyzer %s must be PrivateAssets=all with no Version" % e.get("Include"))
        if e.tag not in ("PackageReference", "AdditionalFiles"):
            fail("build-props", "item %s is outside the allowlist" % e.tag)
    if not any(e.tag == "AdditionalFiles" and "BannedSymbols.txt" in (e.get("Include") or "") for e in refs):
        fail("build-props", "BannedSymbols.txt is not wired as AdditionalFiles")
    bs = rd("BannedSymbols.txt") or ""
    for sym in ("DateTime.get_UtcNow", "System.Random", "Guid.NewGuid", "GetEnvironmentVariable"):
        if sym not in bs:
            fail("build-props", "BannedSymbols.txt does not ban %s" % sym)

PROPS_OK = {"OutputType", "InvariantGlobalization", "UseAppHost", "IsPackable", "IsTestProject"}
ITEMS_OK = {"ProjectReference", "PackageReference", "FrameworkReference", "Using", "InternalsVisibleTo", "Content"}

def project_refs(rel):
    root = xml(rel, "project-props")
    if root is None:
        return None
    return root

@rule("project-props")
def _():
    for rel in CSPROJ:
        root = project_refs(rel)
        if root is None:
            continue
        sdk = root.get("Sdk")
        want = "Microsoft.NET.Sdk.Web" if rel.endswith("Svc.Shell.csproj") else "Microsoft.NET.Sdk"
        if root.tag != "Project" or sdk != want or set(root.attrib) != {"Sdk"}:
            fail("project-props", "%s must be <Project Sdk=%s>" % (rel, want))
        for c in root:
            if c.tag == "PropertyGroup":
                if c.attrib:
                    fail("project-props", "%s: a conditional PropertyGroup" % rel)
                for p in c:
                    if p.tag not in PROPS_OK or p.attrib:
                        fail("project-props", "%s: property %s is outside the allowlist (Nullable, warnings, analysis are inherited)" % (rel, p.tag))
            elif c.tag == "ItemGroup":
                if c.attrib:
                    fail("project-props", "%s: a conditional ItemGroup" % rel)
                for it in c:
                    if it.tag not in ITEMS_OK:
                        fail("project-props", "%s: item %s is outside the allowlist" % (rel, it.tag))
                    if it.tag == "PackageReference" and (set(it.attrib) - {"Include"} or len(it)):
                        fail("project-props", "%s: PackageReference %s carries Version/VersionOverride/metadata (versions are central)" % (rel, it.get("Include")))
                    if it.tag == "Content" and "tests/" not in rel:
                        fail("project-props", "%s: Content outside the test project" % rel)
            else:
                fail("project-props", "%s: element %s is outside the allowlist (no Target, Import, Choose)" % (rel, c.tag))

def refs_of(rel):
    root = xml(rel, "zones")
    if root is None:
        return None, None
    pr = [os.path.basename(e.get("Include", "")).replace(".csproj", "") for e in root.iter("ProjectReference")]
    pk = [e.get("Include") for e in root.iter("PackageReference")]
    return pr, pk

@rule("zones")
def _():
    want = {"src/Svc.Core/Svc.Core.csproj": ([], []),
            "src/Svc.Orchestration/Svc.Orchestration.csproj": (["Svc.Core"], [])}
    for rel, (wp, wk) in want.items():
        pr, pk = refs_of(rel)
        if pr is None:
            continue
        if pr != wp:
            fail("zones", "%s project references %s, must be %s" % (rel, pr, wp))
        if pk != wk:
            fail("zones", "%s package references %s, must be none (zones stay free of packages)" % (rel, pk))
    pr, _pk = refs_of("src/Svc.Shell/Svc.Shell.csproj")
    if pr is not None and sorted(pr) != ["Svc.Core", "Svc.Orchestration"]:
        fail("zones", "the shell must reference exactly core and orchestration, got %s" % pr)
    sl = rd("Svc.slnx", "zones") or ""
    for rel in CSPROJ:
        if rel not in sl:
            fail("zones", "Svc.slnx does not list %s" % rel)
    t = rd("tests/Svc.Tests/Architecture/BoundaryTests.cs")
    if t is None or "GetReferencedAssemblies" not in t or "DoesNotContain" not in t:
        fail("zones", "no boundary test (tests/Svc.Tests/Architecture/BoundaryTests.cs must assert the referenced assemblies)")

def strip_comments(s):
    s = re.sub(r"/\*.*?\*/", "", s, flags=re.S)
    return re.sub(r"//[^\n]*", "", s)

ZONE_BAN = {
 "src/Svc.Core": r"\busing\s+(Microsoft|System\.(Net|IO|Diagnostics|Threading|Text\.Json|Data)|OpenTelemetry|Svc\.(Orchestration|Shell))|\b(DateTime|DateTimeOffset|TimeProvider|Environment|Console|Random|File|Directory|HttpClient|Process|Thread|Task)\.|\bGuid\.NewGuid|\basync\b",
 "src/Svc.Orchestration": r"\busing\s+(Microsoft|System\.(Net|IO|Text\.Json|Data)|OpenTelemetry|Svc\.Shell)|\b(DateTime|DateTimeOffset|Environment|Console|Random|File|Directory|HttpClient|Process)\.|\bGuid\.NewGuid",
}

@rule("zone-sources")
def _():
    for z, pat in ZONE_BAN.items():
        files = walk(z, ".cs")
        if not files:
            fail("zone-sources", "no sources under %s" % z)
        for f in files:
            m = re.search(pat, strip_comments(rd(f) or ""))
            if m:
                fail("zone-sources", "%s uses %r: this zone has no ambient I/O, clock, environment or web" % (f, m.group(0)))

@rule("lock-files")
def _():
    cen = xml("Directory.Packages.props", "lock-files")
    central = {e.get("Include"): e.get("Version") for e in cen.iter("PackageVersion")} if cen is not None else {}
    bp = xml("Directory.Build.props", "lock-files")
    common = {e.get("Include") for e in bp.iter("PackageReference")} if bp is not None else set()
    for rel in CSPROJ:
        lk = os.path.join(os.path.dirname(rel), "packages.lock.json")
        j = js(lk, "lock-files")
        if j is None:
            continue
        root = xml(rel, "lock-files")
        want = common | ({e.get("Include") for e in root.iter("PackageReference")} if root is not None else set())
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
                if not re.fullmatch(r"[A-Za-z0-9+/]+={0,2}", e.get("contentHash", "") or ""):
                    fail("lock-files", "%s: %s has no contentHash" % (lk, name))
                if not EXACT.fullmatch(re.sub(r"[-+].*", "", e.get("resolved", "") or "x")):
                    fail("lock-files", "%s: %s resolved %r is not an exact version" % (lk, name, e.get("resolved")))
                if typ == "Direct":
                    direct.add(name)
                    if central.get(name) is not None and e.get("resolved") != central[name]:
                        fail("lock-files", "%s: %s resolved %s but the central version is %s (lock is stale)" % (lk, name, e.get("resolved"), central[name]))
            if direct != want:
                fail("lock-files", "%s: direct set %s differs from the project's references %s (lock is stale)" % (lk, sorted(direct), sorted(want)))

SUPPRESS_PRAGMA = {("src/Svc.Shell/Platform/ServiceConfig.cs", "RS0030")}
SUPPRESS_ATTR = {("src/Svc.Shell/ServiceHost.cs", "CA5350")}
EC_ALLOW = {".editorconfig": {"CA1303", "CA2007", "MA0004"},
            "tests/.editorconfig": {"CA1515", "CA1707", "CA1861", "CA2234", "CA2000", "CA1822", "MA0002", "MA0006", "MA0023"}}

@rule("suppressions")
def _():
    for f in walk("src", ".cs") + walk("tests", ".cs"):
        t = rd(f) or ""
        for m in re.finditer(r"#pragma\s+warning\s+(\w+)\s+([A-Za-z0-9, ]+)", t):
            for code in re.split(r"[, ]+", m.group(2).strip()):
                if m.group(1) in ("disable", "restore") and (f, code) not in SUPPRESS_PRAGMA:
                    fail("suppressions", "%s: #pragma warning %s %s is not allowlisted" % (f, m.group(1), code))
        for m in re.finditer(r"SuppressMessage\(\s*\"[^\"]*\"\s*,\s*\"([A-Z]+[0-9]+)", t):
            if (f, m.group(1)) not in SUPPRESS_ATTR:
                fail("suppressions", "%s: SuppressMessage %s is not allowlisted" % (f, m.group(1)))
        if re.search(r"\[\s*assembly\s*:\s*SuppressMessage|#nullable\s+disable|\bSkipLocalsInit\b", t):
            fail("suppressions", "%s: assembly-wide suppression or nullable disable" % f)
    for f in CSPROJ + ["Directory.Build.props", "Directory.Packages.props"]:
        t = rd(f) or ""
        if re.search(r"<(NoWarn|WarningsAsErrors|TreatWarningsAsErrors\s|Nullable>\s*disable|NullableContextOptions)", t):
            fail("suppressions", "%s sets NoWarn / WarningsAsErrors / nullable off" % f)
    for ec, allowed in EC_ALLOW.items():
        t = rd(ec, "suppressions") or ""
        for ln in t.split("\n"):
            s = ln.strip()
            m = re.fullmatch(r"dotnet_diagnostic\.([A-Z]+[0-9]+)\.severity\s*=\s*(\w+)", s)
            if m:
                if m.group(2) != "none" or m.group(1) not in allowed:
                    fail("suppressions", "%s: %s severity %s is not allowlisted" % (ec, m.group(1), m.group(2)))
            elif re.search(r"severity|generated_code|dotnet_analysis_mode|analyzer_diagnostic", s) and not s.startswith("#"):
                fail("suppressions", "%s: %r changes analyzer behaviour outside the allowlist" % (ec, s))
    t = rd("tests/.editorconfig") or ""
    for code in EC_ALLOW["tests/.editorconfig"]:
        if "dotnet_diagnostic.%s.severity" % code not in t:
            pass

@rule("env-one-place")
def _():
    pat = r"GetEnvironmentVariable|GetEnvironmentVariables|AddEnvironmentVariables|IConfiguration|\.Configuration\s*\[|GetSection\(|GetValue<|ExpandEnvironmentVariables"
    readers = sorted(f for f in walk("src", ".cs") if re.search(pat, strip_comments(rd(f) or "")))
    if readers != ["src/Svc.Shell/Platform/ServiceConfig.cs"]:
        fail("env-one-place", "environment/configuration read in: %s (must be only src/Svc.Shell/Platform/ServiceConfig.cs)" % readers)

@rule("config-keys")
def _():
    cfg, rm = rd("src/Svc.Shell/Platform/ServiceConfig.cs", "config-keys"), rd("README.md", "config-keys")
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

def lock_images():
    t = rd("image.lock", "image-digest")
    out = {}
    if t is None:
        return out
    for ln in t.split("\n"):
        if ln.startswith("#") or not ln.strip():
            continue
        m = re.fullmatch(r"([A-Z_]+)=(\S+)", ln)
        if not m:
            fail("image-digest", "image.lock line %r is not KEY=value" % ln[:40]); continue
        if m.group(1) in out:
            fail("image-digest", "duplicate key %s" % m.group(1))
        out[m.group(1)] = m.group(2)
    return out

@rule("image-digest")
def _():
    im = lock_images()
    if set(im) != {"SDK_IMAGE", "RUNTIME_IMAGE"}:
        fail("image-digest", "image.lock keys must be exactly SDK_IMAGE and RUNTIME_IMAGE, got %s" % sorted(im))
    for k, v in im.items():
        if not re.fullmatch(r"[a-z0-9][a-z0-9./_-]*(:[A-Za-z0-9._-]+)?@sha256:[0-9a-f]{64}", v) or ":latest@" in v:
            fail("image-digest", "%s is not a tagged-or-bare image pinned by sha256 digest" % k)
    if "chiseled" not in im.get("RUNTIME_IMAGE", "chiseled"):
        fail("image-digest", "RUNTIME_IMAGE is not a chiseled image")

@rule("dockerfile")
def _():
    t = rd("Dockerfile", "dockerfile")
    if t is None:
        return
    joined = re.sub(r"\\\n", " ", t)
    lines = [l.strip() for l in joined.split("\n") if l.strip() and not l.strip().startswith("#")]
    froms = [l for l in lines if l.upper().startswith("FROM ")]
    if len(froms) != 2 or not re.fullmatch(r"FROM \$\{SDK_IMAGE\}( AS build)?", froms[0]) or froms[1] != "FROM ${RUNTIME_IMAGE}":
        fail("dockerfile", "FROM must be exactly the build stage from ${SDK_IMAGE} and the runtime stage from ${RUNTIME_IMAGE}: %s" % froms)
    if [l for l in lines if re.match(r"ARG (SDK|RUNTIME)_IMAGE\S", l)]:
        fail("dockerfile", "an image ARG carries a default (the digest lives in image.lock only)")
    users = [l for l in lines if l.upper().startswith("USER ")]
    if not users or not re.fullmatch(r"USER [1-9][0-9]*", users[-1]) or lines.index(users[-1]) < lines.index(froms[-1]) if len(froms) == 2 and users else True:
        fail("dockerfile", "the runtime stage must end with a numeric non-root USER (not 0)")
    restores = [l for l in lines if re.search(r"dotnet restore", l)]
    if not restores or any("--locked-mode" not in l for l in restores) or any(re.search(r"RestoreLockedMode=false|--force-evaluate|--no-cache", l) for l in restores):
        fail("dockerfile", "every dotnet restore must use --locked-mode")
    for l in lines:
        if re.search(r"dotnet (publish|build)", l) and "--no-restore" not in l:
            fail("dockerfile", "%r restores implicitly (use --no-restore after the locked restore)" % l[:40])
        if re.match(r"ADD\s+https?://", l) or re.search(r"curl|wget", l):
            fail("dockerfile", "network fetch in the image build: %r" % l[:40])
    ep = [l for l in lines if l.startswith("ENTRYPOINT")]
    if len(ep) != 1 or not re.fullmatch(r'ENTRYPOINT \["dotnet", "Svc\.Shell\.dll"\]', ep[0]):
        fail("dockerfile", "ENTRYPOINT must be the exec form of dotnet Svc.Shell.dll")
    if not [l for l in lines if l.startswith("HEALTHCHECK") and "--healthcheck" in l]:
        fail("dockerfile", "no HEALTHCHECK running the binary's --healthcheck mode")
    if not any(re.fullmatch(r"EXPOSE 8080", l) for l in lines) or not any(l.startswith("STOPSIGNAL SIGTERM") for l in lines):
        fail("dockerfile", "EXPOSE 8080 and STOPSIGNAL SIGTERM are required")
    if "COPY --from=build" not in joined:
        fail("dockerfile", "the runtime stage does not copy from the build stage")

def make_targets():
    t = (rd("Makefile", "makefile") or "") + "\n" + (rd("unit.mk", "makefile") or "")
    t = re.sub(r"\\\n", " ", t)
    tg, cur = {}, None
    for ln in t.split("\n"):
        m = re.match(r"^([A-Za-z][A-Za-z0-9_-]*):(?!=)\s*(.*)$", ln)
        if m:
            cur = m.group(1); tg[cur] = {"pre": m.group(2).split("#")[0].split(), "rec": []}
        elif ln.startswith("\t") and cur:
            tg[cur]["rec"].append(ln[1:])
        elif ln.strip() and not ln.startswith("#"):
            cur = None if not ln.startswith(" ") else cur
    return tg, t

@rule("makefile")
def _():
    tg, t = make_targets()
    need = {"check-fast": {"preflight", "restore", "format", "build", "test"},
            "verify": {"check-fast", "test-architecture", "mutate", "audit"}}
    for k, pre in need.items():
        if k not in tg:
            fail("makefile", "target %s missing" % k); continue
        if not pre <= set(tg[k]["pre"]):
            fail("makefile", "%s must depend on %s, has %s" % (k, sorted(pre), tg[k]["pre"]))
    flags = {"restore": "--locked-mode", "format": "--verify-no-changes", "build": "-warnaserror", "test": "dotnet test",
             "test-architecture": "Architecture", "mutate": "stryker-orchestration.json", "audit": "audit.sh", "preflight": "unit-check.sh"}
    for k, f in flags.items():
        if k not in tg or not any(f in r for r in tg[k]["rec"]):
            fail("makefile", "target %s has no recipe containing %s" % (k, f))
    if "mutate" in tg and not any("stryker-core.json" in r for r in tg["mutate"]["rec"]):
        fail("makefile", "mutate does not run the core configuration")
    for k, v in tg.items():
        for r in v["rec"]:
            if r.startswith("-") or r.rstrip().endswith("|| true"):
                fail("makefile", "target %s ignores a failure: %r" % (k, r[:50]))
            if "RestoreLockedMode=false" in r and k != "relock":
                fail("makefile", "target %s unlocks the restore (only relock may)" % k)
    if "restore" in tg and any(re.search(r"RestoreLockedMode=false|--force-evaluate", r) for r in tg["restore"]["rec"]):
        fail("makefile", "restore is not in locked mode")
    if "unit.mk" and "IN :=" not in t or "gates/in-dotnet.sh" not in t:
        fail("makefile", "recipes do not run through gates/in-dotnet.sh")

@rule("tools")
def _():
    j = js(".config/dotnet-tools.json", "tools")
    if isinstance(j, dict):
        tools = j.get("tools")
        if set(j) != {"version", "isRoot", "tools"} or not isinstance(tools, dict) or "dotnet-stryker" not in tools:
            fail("tools", "dotnet-tools.json must be {version,isRoot,tools} with dotnet-stryker")
        else:
            for n, e in tools.items():
                if not isinstance(e, dict) or not EXACT.fullmatch(str(e.get("version", ""))) or e.get("rollForward") is not False:
                    fail("tools", "tool %s needs an exact version and rollForward false" % n)
    for z in ("core", "orchestration"):
        s = js("tests/Svc.Tests/stryker-%s.json" % z, "tools")
        c = s.get("stryker-config") if isinstance(s, dict) else None
        if not isinstance(c, dict):
            fail("tools", "stryker-%s.json has no stryker-config" % z); continue
        brk = (c.get("thresholds") or {}).get("break")
        if not isinstance(brk, int) or brk < 70:
            fail("tools", "stryker-%s.json break threshold %r is below 70" % (z, brk))
        if c.get("project") != "Svc.%s.csproj" % z.capitalize():
            fail("tools", "stryker-%s.json mutates %r" % (z, c.get("project")))
        if "mutate" in c or "ignore-mutations" in c or "ignore-methods" in c:
            fail("tools", "stryker-%s.json narrows what is mutated (mutate/ignore-*)" % z)

def yaml_names(rel, r):
    t = rd(rel, r)
    return re.findall(r"^- name: (\S+)$", t, re.M) if t is not None else []

@rule("observability")
def _():
    mm = yaml_names("observability/emitted-metrics.yaml", "observability")
    if len(mm) < 3 or any(not re.fullmatch(r"svc_[a-z_]+", m) for m in mm):
        fail("observability", "metrics must be >= 3 and named svc_[a-z_]+: %s" % mm)
    src = "\n".join(strip_comments(rd(f) or "") for f in walk("src", ".cs"))
    code = set(re.findall(r'Create(?:Counter|UpDownCounter|Histogram|Gauge|ObservableGauge|ObservableCounter|ObservableUpDownCounter)(?:<[^>]*>)?\(\s*"([^"]+)"', src))
    if code != set(mm):
        fail("observability", "metrics in src %s differ from the manifest %s" % (sorted(code), sorted(mm)))
    sm = yaml_names("observability/spans.yaml", "observability")
    orch = "\n".join(strip_comments(rd(f) or "") for f in walk("src/Svc.Orchestration", ".cs"))
    spans = set(re.findall(r'"(svc\.[a-z_.]+)"', orch))
    if spans != set(sm) or not sm:
        fail("observability", "spans in src %s differ from the manifest %s" % (sorted(spans), sorted(sm)))
    if "AddAspNetCoreInstrumentation" not in src or "AddMeter" not in src or "AddSource" not in src:
        fail("observability", "the host does not wire OpenTelemetry tracing + metrics")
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
    for g in ("check-fast", "verify", "test"):
        if "check-fast" in t and g not in make_targets()[0]:
            fail("production-yaml", "gate %s is not a make target" % g)

@rule("gitignore")
def _():
    t = rd(".gitignore", "gitignore") or ""
    have = {l.strip() for l in t.split("\n")}
    for p in ("bin/", "obj/", "TestResults/", "StrykerOutput/", ".cache/"):
        if p not in have:
            fail("gitignore", "%s is not ignored" % p)

@rule("dockerignore")
def _():
    have = {l.strip() for l in (rd(".dockerignore", "dockerignore") or "").split("\n")}
    for p in ("**/bin/", "**/obj/", ".cache/", ".git/"):  # a bare obj/ would match the root only and let src/*/obj through
        if p not in have:
            fail("dockerignore", "%s is not excluded from the image build context" % p)

@rule("workflow")
def _():
    t = rd(".github/workflows/dotnet-unit.yml", "workflow")
    if t is None:
        return
    uses = re.findall(r"^\s*-?\s*uses: (\S+)", t, re.M)
    if not uses:
        fail("workflow", "no uses: line parsed")
    for u in uses:
        if not re.fullmatch(r"[\w./-]+@[0-9a-f]{40}", u):
            fail("workflow", "action %s is not pinned by commit SHA" % u)
    if "secrets." in t or "pull_request_target" in t:
        fail("workflow", "the workflow reads secrets or runs on pull_request_target")
    for j in ("check-fast:", "verify:", "make check-fast", "make verify"):
        if j not in t:
            fail("workflow", "%s is missing" % j)
    if not re.search(r"^permissions:\n  contents: read$", t, re.M):
        fail("workflow", "permissions are not read-only")

SECRET = re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----|AKIA[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{36}|xox[abp]-[0-9A-Za-z-]{10,}")

@rule("secrets")
def _():
    for r_, ds, fs in os.walk(D):
        ds[:] = [x for x in ds if x not in ("bin", "obj", ".cache")]
        for f in fs:
            if f == "packages.lock.json":
                continue
            p = os.path.join(r_, f)
            try:
                if SECRET.search(open(p, encoding="utf-8", errors="ignore").read()):
                    fail("secrets", "secret-looking material in %s" % os.path.relpath(p, D))
            except OSError:
                pass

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

@rule("manifest")
def _():
    if not MANIFEST:
        return
    t = open(os.path.join(HERE, "module.json"), encoding="utf-8").read() if os.path.isfile(os.path.join(HERE, "module.json")) else None
    if t is None:
        return fail("manifest", "module.json missing at the module root")
    try:
        m = json.loads(t)
    except ValueError as e:
        return fail("manifest", "module.json is not valid JSON: %s" % e)
    if (m.get("id"), m.get("unit_kind"), m.get("source")) != ("service-dotnet", "service", "template"):
        fail("manifest", "id/unit_kind/source must be service-dotnet/service/template")
    if m.get("unit") != {"kind": "service", "language": "dotnet"}:
        fail("manifest", "unit must be {kind: service, language: dotnet}")
    if set(m.get("slots", {})) != {"SERVICE", "OWNER"}:
        fail("manifest", "slots must be SERVICE and OWNER")
    pl = m.get("placement", {})
    pats = [(glob_re(g), g) for g in pl]
    for r_, ds, fs in os.walk(D):
        ds[:] = [x for x in ds if x not in ("bin", "obj", ".cache", "TestResults", "StrykerOutput")]
        for f in fs:
            rel = os.path.relpath(os.path.join(r_, f), D)
            hit = [g for rx, g in pats if rx.match(rel)]
            if not hit:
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
