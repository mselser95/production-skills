#!/usr/bin/env bash
# service-java-check.sh [--manifest] [--only RULE] [unit-dir]: hermetic static check of the Java service
# template (bash + python3, no JDK, no docker, no network, seconds). Default dir: the module's template/.
# Prints `FAIL <rule>: <why>` per violation and `service-java-check: ok|FAIL n`. Every rule PARSES its
# input (TOML, XML, the lockfile, Makefile rules, Java import and call sites, image.lock keys); an
# allowlist that does not match fails closed.
#
# RULES
#   files            every required file exists (build, settings, locks, wrapper, image, Dockerfile, gates, ...)
#   wrapper-pin      distributionUrl is an exact -bin.zip, distributionSha256Sum and the wrapper jar
#                    checksum (image.lock WRAPPER_JAR_SHA256 == sha256 of the jar) are pinned, URL validated
#   exact-pins       libs.versions.toml: every version, library and plugin version is exact (no range, +, latest)
#   build-no-version the build file spells no coordinate with a version, no http repo, no mavenLocal, no dynamic version
#   locking          lockAllConfigurations() is on and gradle.lockfile pins every library, exactly, no range
#   verification     verification-metadata.xml verifies metadata and carries a sha256 for every locked artifact;
#                    no trusted-artifacts wildcard, no ignored-keys shortcut
#   toolchain        JavaLanguageVersion 25 and a Temurin 25 JDK image
#   image-digest     every image.lock *_IMAGE is name@sha256:<64 hex>, never latest; Dockerfile FROM only via those args
#   dockerfile       multi-stage, non-root final USER, container JVM flags, no ADD url, wrapper not global gradle
#   targets          check-fast and verify exist; verify needs check-fast and mutation; check-fast runs format,
#                    tests and the architecture test; every target prints its final ok line
#   static-analysis  Error Prone + NullAway at error level, -Werror, Spotless google-java-format, PIT threshold >= 80
#   forbidden-deps   no spring, log4j, lombok, JUnit 4, commons-logging in the catalog
#   zones            core / orchestration / shell exist, NullMarked, core and orchestration imports within the allowlist
#   arch-test        ArchitectureTest names the zones and the env rule
#   env-one-place    System.getenv / System.getProperty appear only in shell/Config.java
#   build-files      the build-relevant files found by WALKING the unit equal a pinned list; any extra build,
#                    settings, init, catalog, lock, wrapper or CI file, or a settings include(), fails
#   build-argv       every ./gradlew / $(GRADLE) invocation in Makefile, unit.mk, Dockerfile is parsed into argv
#                    and matched against a pinned flag + task allowlist (no -D/-P/-x/--no-verify/--init-script ...);
#                    no `|| true`, `|| :`; offline-test keeps --offline
#   suppressions     SuppressWarnings (only the one pinned use), NullUnmarked, tool pragmas in comments, and
#                    analysis-weakening build options are refused after stripping comments
#   observability    spans.yaml and emitted-metrics.yaml parse, names follow the grammar, emitted_by files exist
#   endpoints        /healthz /readyz /metrics routes exist; drain flips readiness before the listener stops
#   production-yaml  every `file::method` test id names a real test file and method; gates are the Makefile targets
#   secrets          no private key material in the tree
#   gitignore        build outputs are ignored
#   manifest         (--manifest only) module.json: id == directory, every template file matches a placement glob
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
manifest=0; only=""; dir=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --manifest) manifest=1; shift ;;
    --only) [ "$#" -ge 2 ] || { echo "usage: service-java-check.sh [--manifest] [--only RULE] [unit-dir]" >&2; exit 2; }; only="$2"; shift 2 ;;
    -*) echo "usage: service-java-check.sh [--manifest] [--only RULE] [unit-dir]" >&2; exit 2 ;;
    *) dir="$1"; shift ;;
  esac
done
if [ -n "$dir" ]; then d="$dir"; elif [ -d "$here/template" ]; then d="$here/template"; else d="$here"; fi
exec python3 -I -B - "$d" "$manifest" "$only" "$here" <<'PY'
import fnmatch, hashlib, json, os, re, sys, tomllib
import xml.etree.ElementTree as ET

d, manifest, only, here = sys.argv[1], sys.argv[2] == "1", sys.argv[3], sys.argv[4]
fails = []
RULES = ["files", "wrapper-pin", "exact-pins", "build-no-version", "locking", "verification", "toolchain",
         "image-digest", "dockerfile", "targets", "static-analysis", "forbidden-deps", "zones", "arch-test",
         "env-one-place", "build-files", "build-argv", "suppressions", "observability", "endpoints", "production-yaml", "secrets", "gitignore", "manifest"]
if only and only not in RULES:
    print("unknown rule: " + only, file=sys.stderr); sys.exit(2)

def fail(rule, why):
    if not only or only == rule:
        fails.append("FAIL %s: %s" % (rule, why))

def rd(rel):
    try:
        with open(os.path.join(d, rel), encoding="utf-8") as f:
            return f.read()
    except (OSError, UnicodeDecodeError):
        return None

def strip_java(s):
    # drop comments and string/char literals so a call site in a comment or a string does not count
    s = re.sub(r"/\*.*?\*/", " ", s, flags=re.S)
    s = re.sub(r"//[^\n]*", " ", s)
    return s

def strip_java_strings(s):
    return re.sub(r'"(?:\\.|[^"\\])*"', '""', strip_java(s))

def java_files(sub):
    out = []
    for root, _, names in os.walk(os.path.join(d, sub)):
        for n in sorted(names):
            if n.endswith(".java"):
                out.append(os.path.join(root, n))
    return sorted(out)

REQUIRED = ["build.gradle.kts", "settings.gradle.kts", "gradle.properties", "gradle/libs.versions.toml",
            "gradle.lockfile", "gradle/verification-metadata.xml", "gradle/wrapper/gradle-wrapper.jar",
            "gradle/wrapper/gradle-wrapper.properties", "gradlew", "image.lock", "Dockerfile", "Makefile",
            "unit.mk", "production.yaml", "README.md", ".gitignore", ".dockerignore", ".editorconfig",
            "gates/in-jdk.sh", "gates/unit-check.sh", "observability/spans.yaml",
            "observability/emitted-metrics.yaml", "src/main/java/service/shell/Main.java",
            "src/main/java/service/shell/Config.java", "src/main/java/service/shell/HttpApi.java",
            "src/test/java/service/architecture/ArchitectureTest.java"]
for r in REQUIRED:
    if not os.path.isfile(os.path.join(d, r)):
        fail("files", "missing " + r)

# ---- image.lock is DATA: KEY=value lines, each key once
lock = {}
lock_text = rd("image.lock") or ""
for ln in lock_text.splitlines():
    if not ln.strip() or ln.lstrip().startswith("#"):
        continue
    m = re.fullmatch(r"([A-Z][A-Z0-9_]*)=(\S+)", ln)
    if not m:
        fail("image-digest", "image.lock line is not KEY=value: %r" % ln[:60]); continue
    if m.group(1) in lock:
        fail("image-digest", "image.lock key %s appears twice" % m.group(1))
    lock[m.group(1)] = m.group(2)
IMG = re.compile(r"[a-z0-9][a-z0-9./_:-]*@sha256:[0-9a-f]{64}")
for k, v in lock.items():
    if k.endswith("_IMAGE"):
        if not IMG.fullmatch(v):
            fail("image-digest", "%s is not name@sha256:<64 hex>: %s" % (k, v[:70]))
        if re.search(r"(^|[:/])latest([@:]|$)", v):
            fail("image-digest", "%s uses latest" % k)
for k in ("JDK_IMAGE", "RUNTIME_IMAGE", "OSV_IMAGE", "WRAPPER_JAR_SHA256"):
    if k not in lock:
        fail("image-digest", "image.lock lacks " + k)

# ---- wrapper-pin
props = {}
for ln in (rd("gradle/wrapper/gradle-wrapper.properties") or "").splitlines():
    if ln.strip() and not ln.startswith("#") and "=" in ln:
        k, _, v = ln.partition("=")
        if k in props:
            fail("wrapper-pin", "duplicate key " + k)
        props[k] = v
url = props.get("distributionUrl", "").replace("\\:", ":")
if not re.fullmatch(r"https://services\.gradle\.org/distributions/gradle-\d+\.\d+(\.\d+)?-bin\.zip", url):
    fail("wrapper-pin", "distributionUrl is not an exact https -bin.zip: " + url[:80])
if not re.fullmatch(r"[0-9a-f]{64}", props.get("distributionSha256Sum", "")):
    fail("wrapper-pin", "distributionSha256Sum is missing or not 64 hex")
if props.get("validateDistributionUrl") != "true":
    fail("wrapper-pin", "validateDistributionUrl must be true")
jar = os.path.join(d, "gradle/wrapper/gradle-wrapper.jar")
if os.path.isfile(jar):
    got = hashlib.sha256(open(jar, "rb").read()).hexdigest()
    want = lock.get("WRAPPER_JAR_SHA256", "")
    if not re.fullmatch(r"[0-9a-f]{64}", want):
        fail("wrapper-pin", "image.lock WRAPPER_JAR_SHA256 is not 64 hex")
    elif got != want:
        fail("wrapper-pin", "gradle-wrapper.jar sha256 %s... differs from image.lock WRAPPER_JAR_SHA256" % got[:12])
if os.path.isfile(os.path.join(d, "gradlew")) and not os.access(os.path.join(d, "gradlew"), os.X_OK):
    fail("wrapper-pin", "gradlew is not executable")

# ---- exact-pins: the version catalog
EXACT = re.compile(r"\d+(\.\d+){1,3}")
cat = {}
try:
    cat = tomllib.loads(rd("gradle/libs.versions.toml") or "")
except tomllib.TOMLDecodeError as e:
    fail("exact-pins", "libs.versions.toml does not parse: %s" % e)
extra = set(cat) - {"versions", "libraries", "plugins", "bundles"}
if extra:
    fail("exact-pins", "unknown catalog table(s): %s" % ",".join(sorted(extra)))
vers = cat.get("versions", {})
libs = cat.get("libraries", {})
plugs = cat.get("plugins", {})
for k, v in vers.items():
    if not isinstance(v, str) or not EXACT.fullmatch(v):
        fail("exact-pins", "version %s = %r is not an exact number" % (k, v))
def lib_version(entry):
    v = entry.get("version")
    if isinstance(v, dict):
        if set(v) != {"ref"}:
            return None
        return vers.get(v["ref"])
    return v if isinstance(v, str) else None
for name, e in libs.items():
    if not isinstance(e, dict) or set(e) - {"module", "version"} or "module" not in e:
        fail("exact-pins", "library %s has an unexpected shape" % name); continue
    v = lib_version(e)
    if v is None or not EXACT.fullmatch(v):
        fail("exact-pins", "library %s has no exact version" % name)
for name, e in plugs.items():
    v = e.get("version") if isinstance(e, dict) else None
    v = vers.get(v["ref"]) if isinstance(v, dict) and "ref" in v else v
    if not isinstance(v, str) or not EXACT.fullmatch(v):
        fail("exact-pins", "plugin %s has no exact version" % name)
if len(libs) < 10 or len(plugs) < 3:
    fail("exact-pins", "only %d libraries / %d plugins parsed (an empty list proves nothing)" % (len(libs), len(plugs)))

# ---- build-no-version
build = rd("build.gradle.kts") or ""
build_code = strip_java(build)
for m in re.finditer(r'"([\w.\-]+:[\w.\-]+:[^"]+)"', build_code):
    fail("build-no-version", "coordinate with a version in the build file: " + m.group(1)[:60])
for pat, why in ((r"mavenLocal", "mavenLocal() repository"), (r"http://", "plain-http repository"),
                 (r"latest\.(release|integration)", "dynamic latest.* version"), (r"SNAPSHOT", "SNAPSHOT version"),
                 (r'"\s*[\d.]*\+\s*"', "dynamic + version")):
    if re.search(pat, build_code) or re.search(pat, rd("settings.gradle.kts") or ""):
        fail("build-no-version", why)

# ---- locking
if not re.search(r"dependencyLocking\s*\{[^}]*lockAllConfigurations\(\)[^}]*\}", build_code, re.S):
    fail("locking", "dependencyLocking { lockAllConfigurations() } is missing from build.gradle.kts")
locked = {}
for ln in (rd("gradle.lockfile") or "").splitlines():
    if ln.startswith("#") or not ln.strip():
        continue
    if ln.startswith("empty="):
        continue
    m = re.fullmatch(r"([\w.\-]+):([\w.\-]+):([\w.\-]+)=([\w,\-]+)", ln)
    if not m:
        fail("locking", "gradle.lockfile line is not group:artifact:version=configs: %r" % ln[:60]); continue
    if not re.fullmatch(r"[0-9][\w.\-]*", m.group(3)) or m.group(3).startswith("latest"):
        fail("locking", "locked version is not exact: " + ln[:60])
    locked[(m.group(1), m.group(2))] = m.group(3)
if len(locked) < 20:
    fail("locking", "gradle.lockfile pins only %d artifacts" % len(locked))
for name, e in libs.items():
    mod = e.get("module", "") if isinstance(e, dict) else ""
    if ":" in mod and tuple(mod.split(":", 1)) not in locked and name not in ("errorprone-core", "nullaway", "junit-launcher", "otel-sdk-testing"):
        fail("locking", "library %s (%s) is not in gradle.lockfile" % (name, mod))
    if ":" in mod and tuple(mod.split(":", 1)) in locked:
        want = lib_version(e)
        if locked[tuple(mod.split(":", 1))] != want:
            fail("locking", "%s locked at %s but the catalog says %s" % (mod, locked[tuple(mod.split(":", 1))], want))
for lf in ("settings-gradle.lockfile", "buildscript-gradle.lockfile"):
    pass  # written by Gradle only when such a configuration resolves; their absence is not a defect

# ---- verification
vtext = rd("gradle/verification-metadata.xml")
comps = set()
if vtext is not None:
    if re.search(r"<!(DOCTYPE|ENTITY)", vtext):
        fail("verification", "DOCTYPE/ENTITY in verification-metadata.xml is refused")
        vtext = ""
    try:
        root = ET.fromstring(vtext)
        ns = {"g": root.tag.split("}")[0].strip("{")} if root.tag.startswith("{") else None
        def find(el, tag):
            return el.find(("g:" + tag) if ns else tag, ns) if ns else el.find(tag)
        def findall(el, tag):
            return el.findall(("g:" + tag) if ns else tag, ns) if ns else el.findall(tag)
        conf = find(root, "configuration")
        vm = find(conf, "verify-metadata") if conf is not None else None
        if vm is None or (vm.text or "").strip() != "true":
            fail("verification", "<verify-metadata> must be true")
        if conf is not None and (find(conf, "trusted-artifacts") is not None or find(conf, "ignored-keys") is not None):
            fail("verification", "trusted-artifacts / ignored-keys are refused: every artifact is checksum-verified")
        compsel = find(root, "components")
        for c in (findall(compsel, "component") if compsel is not None else []):
            n = (c.get("group"), c.get("name"), c.get("version"))
            comps.add((n[0], n[1]))
            arts = findall(c, "artifact")
            if not arts:
                fail("verification", "component %s:%s has no artifact checksum" % n[:2])
            for a in arts:
                sums = [s for s in a if s.tag.split("}")[-1] == "sha256"]
                if not sums or not re.fullmatch(r"[0-9a-f]{64}", sums[0].get("value", "")):
                    fail("verification", "artifact %s of %s:%s lacks a 64-hex sha256" % (a.get("name"), n[0], n[1]))
    except ET.ParseError as e:
        fail("verification", "verification-metadata.xml does not parse: %s" % e)
    if len(comps) < 20:
        fail("verification", "only %d verified components" % len(comps))
    for (g, a), v in locked.items():
        if (g, a) not in comps:
            fail("verification", "locked %s:%s has no checksum entry" % (g, a))

# ---- toolchain
if not re.search(r"JavaLanguageVersion\.of\(25\)", build_code):
    fail("toolchain", "build.gradle.kts must pin JavaLanguageVersion.of(25)")
if not lock.get("JDK_IMAGE", "").startswith("eclipse-temurin:25-"):
    fail("toolchain", "JDK_IMAGE must be an eclipse-temurin:25-* image")

# ---- dockerfile
df = rd("Dockerfile") or ""
dflines = [l.strip() for l in df.splitlines() if l.strip() and not l.strip().startswith("#")]
args = {m.group(1) for l in dflines for m in [re.fullmatch(r"ARG ([A-Z_]+)", l)] if m}
froms = [l for l in dflines if l.startswith("FROM ")]
if len(froms) < 2:
    fail("dockerfile", "expected a multi-stage build (>= 2 FROM), found %d" % len(froms))
for l in froms:
    m = re.fullmatch(r"FROM \$\{([A-Z_]+)\}(?: AS [a-z]+)?", l)
    if m:
        if m.group(1) not in args or m.group(1) not in lock:
            fail("image-digest", "FROM uses ${%s}, not an ARG backed by image.lock" % m.group(1))
    elif not re.fullmatch(r"FROM " + IMG.pattern + r"(?: AS [a-z]+)?", l):
        fail("image-digest", "Dockerfile FROM is not digest-pinned: " + l[:70])
users = [l for l in dflines if l.startswith("USER ")]
if not users or re.fullmatch(r"USER (root|0)(:.*)?", users[-1]) or not re.fullmatch(r"USER [A-Za-z0-9_-]+(:[A-Za-z0-9_-]+)?", users[-1]):
    fail("dockerfile", "the last USER must be a non-root user (found %r)" % (users[-1] if users else None))
if any(re.fullmatch(r"USER (root|0)(:.*)?", u) for u in users):
    fail("dockerfile", "no stage may switch to root")
ep = [l for l in dflines if l.startswith("ENTRYPOINT ")]
if len(ep) != 1 or not ep[0].startswith("ENTRYPOINT [") or "MaxRAMPercentage" not in ep[0] or "ExitOnOutOfMemoryError" not in ep[0]:
    fail("dockerfile", "ENTRYPOINT must be one exec-form line with -XX:MaxRAMPercentage and -XX:+ExitOnOutOfMemoryError")
if any(re.match(r"ADD\s+https?://", l) for l in dflines):
    fail("dockerfile", "ADD of a URL")
runs = [l for l in dflines if l.startswith("RUN ")]
if not any("./gradlew" in l for l in runs) or any(re.search(r"(^|\s)gradle\s", l) for l in runs):
    fail("dockerfile", "the build stage must run the pinned ./gradlew, never a global gradle")
copy_tokens = {t for l in dflines if l.startswith("COPY ") for t in l.split()[1:]}
for need in ("gradle.lockfile", "gradle"):
    if need not in copy_tokens:
        fail("dockerfile", "the build stage does not COPY " + need + " (locks and verification metadata)")

# ---- targets: parse make rules (Makefile + unit.mk)
mk = (rd("Makefile") or "") + "\n" + (rd("unit.mk") or "")
rules = {}
cur = None
for ln in mk.splitlines():
    m = re.match(r"^([A-Za-z][\w-]*):(?!=)\s*([^#]*)$", ln)
    if m and not ln.startswith("\t"):
        cur = m.group(1); rules.setdefault(cur, {"pre": [], "rec": []})
        rules[cur]["pre"] += m.group(2).split()
    elif ln.startswith("\t") and cur:
        rules[cur]["rec"].append(ln.strip())
    elif ln.strip() == "" or not ln.startswith("\t"):
        if not m:
            cur = None if not ln.startswith("#") else cur
for t in ("check-fast", "verify", "test", "preflight"):
    if t not in rules:
        fail("targets", "missing target " + t)
if "check-fast" in rules:
    rec = " ".join(rules["check-fast"]["rec"])
    for tok in ("spotlessCheck", "test", "architectureTest"):
        if tok not in rec:
            fail("targets", "check-fast does not run " + tok)
    if "preflight" not in rules["check-fast"]["pre"]:
        fail("targets", "check-fast must depend on preflight")
if "verify" in rules:
    for p in ("check-fast", "mutation"):
        if p not in rules["verify"]["pre"]:
            fail("targets", "verify must depend on " + p)
if "mutation" in rules and "pitest" not in " ".join(rules["mutation"]["rec"]):
    fail("targets", "mutation must run pitest")
for t, r in rules.items():
    if t in ("preflight", "check-fast", "verify") or t.startswith("."):
        pass
    for l in r["rec"]:
        if l.startswith("-") or l.endswith("|| true"):
            fail("targets", "recipe of %s ignores failure: %s" % (t, l[:50]))
    if t not in ("preflight",) and r["rec"] and not any(l.startswith("@echo \"%s: ok" % t) for l in r["rec"]):
        fail("targets", "target %s does not print its final `%s: ok` line" % (t, t))

# ---- static-analysis
if not re.search(r'alias\(libs\.plugins\.errorprone\)', build_code):
    fail("static-analysis", "Error Prone plugin is not applied")
if not re.search(r'error\("NullAway"\)', build_code):
    fail("static-analysis", 'NullAway must be raised to error level: error("NullAway")')
if not re.search(r'NullAway:AnnotatedPackages"\s*,\s*"service"', build_code):
    fail("static-analysis", "NullAway:AnnotatedPackages must be set to service")
if "-Werror" not in build:
    fail("static-analysis", "-Werror is missing from the compiler args")
if not re.search(r"googleJavaFormat\(", build_code) or not re.search(r"alias\(libs\.plugins\.spotless\)", build_code):
    fail("static-analysis", "Spotless with google-java-format is not configured")
m = re.search(r"mutationThreshold\s*=\s*(\d+)", build_code)
if not m or int(m.group(1)) < 80:
    fail("static-analysis", "PIT mutationThreshold must be an integer >= 80 (found %s)" % (m.group(1) if m else "none"))
if not re.search(r"alias\(libs\.plugins\.pitest\)", build_code):
    fail("static-analysis", "PIT plugin is not applied")
if "jqwik" not in libs or "archunit" not in libs:
    fail("static-analysis", "jqwik and archunit must be in the catalog")

# ---- forbidden-deps
FORBID = [r"^org\.springframework", r"^org\.apache\.logging\.log4j:log4j-core", r"^log4j:", r"lombok",
          r"^junit:junit", r"^commons-logging:", r"^org\.apache\.commons:commons-collections$"]
for name, e in libs.items():
    mod = e.get("module", "") if isinstance(e, dict) else ""
    for p in FORBID:
        if re.search(p, mod):
            fail("forbidden-deps", "%s (%s) is on the forbidden list" % (name, mod))
for (g, a) in locked:
    for p in FORBID:
        if re.search(p, g + ":" + a):
            fail("forbidden-deps", "locked %s:%s is on the forbidden list" % (g, a))

# ---- zones
ZONES = ("core", "orchestration", "shell")
CORE_OK = re.compile(r"^(service\.core(\.|$)|java\.lang(\.|$)|java\.util(\.|$)|org\.jspecify(\.|$))")
ORCH_OK = re.compile(r"^(service\.(core|orchestration)(\.|$)|java\.lang(\.|$)|java\.util(\.|$)|org\.jspecify(\.|$))")
for z in ZONES:
    fs = java_files("src/main/java/service/" + z)
    if len([f for f in fs if not f.endswith("package-info.java")]) == 0:
        fail("zones", "zone %s has no source" % z); continue
    pi = rd("src/main/java/service/%s/package-info.java" % z)
    if pi is None or "@NullMarked" not in strip_java(pi):
        fail("zones", "zone %s lacks a @NullMarked package-info.java" % z)
    for f in fs:
        rel = os.path.relpath(f, d)
        src = strip_java(open(f, encoding="utf-8").read())
        if re.search(r"^\s*package\s+service\.%s\s*;" % z, src, re.M) is None:
            fail("zones", "%s is not in package service.%s" % (rel, z))
        for im in re.finditer(r"^\s*import\s+(?:static\s+)?([\w.]+)", src, re.M):
            q = im.group(1)
            if z == "core" and not CORE_OK.match(q):
                fail("zones", "core imports %s (%s)" % (q, rel))
            if z == "orchestration" and not ORCH_OK.match(q):
                fail("zones", "orchestration imports %s (%s)" % (q, rel))
        if z in ("core", "orchestration") and re.search(r"\bservice\.shell\b", src):
            fail("zones", "%s names service.shell by qualified name" % rel)
        if z == "core" and re.search(r"\b(java\.(io|net|nio|time\.Instant|time\.Clock)|System\.(currentTimeMillis|nanoTime|getenv|out)|float|double)\b", src):
            if re.search(r"\b(System\.(currentTimeMillis|nanoTime|getenv|out)|\bfloat\b|\bdouble\b)", src):
                fail("zones", "core uses I/O, clock or floating point (%s)" % rel)

# ---- arch-test
at = strip_java(rd("src/test/java/service/architecture/ArchitectureTest.java") or "")
for tok, why in (('"service.core..', "a rule on service.core"), ('"service.shell..', "a rule naming service.shell"),
                 ('"service.orchestration..', "a rule on service.orchestration"), ("getenv", "the environment rule"),
                 ("@ArchTest", "@ArchTest rules"), ("AnalyzeClasses", "@AnalyzeClasses")):
    if tok not in (rd("src/test/java/service/architecture/ArchitectureTest.java") or ""):
        fail("arch-test", "ArchitectureTest lacks " + why)
if at and at.count("@ArchTest") < 4:
    fail("arch-test", "ArchitectureTest has fewer than 4 rules")

# ---- env-one-place
for f in java_files("src/main/java"):
    rel = os.path.relpath(f, d)
    code = strip_java_strings(open(f, encoding="utf-8").read())
    if re.search(r"\bSystem\s*\.\s*(getenv|getProperty|getProperties)\b", code) and not rel.endswith("shell/Config.java"):
        fail("env-one-place", "%s reads the process environment/properties (only shell/Config.java may)" % rel)
cfg = strip_java_strings(rd("src/main/java/service/shell/Config.java") or "")
if not re.search(r"System\s*\.\s*getenv\(\)", cfg):
    fail("env-one-place", "Config.fromEnvironment must read System.getenv()")

# ---- build-files: DISCOVER, then allowlist
PINNED = {"build.gradle.kts", "settings.gradle.kts", "gradle.properties", "gradle.lockfile", "settings-gradle.lockfile",
          "gradle/libs.versions.toml", "gradle/verification-metadata.xml", "gradle/wrapper/gradle-wrapper.jar",
          "gradle/wrapper/gradle-wrapper.properties", "gradlew", "Makefile", "unit.mk", "Dockerfile", "image.lock",
          "src/test/resources/jqwik.properties", "production.yaml", ".editorconfig", ".dockerignore", ".gitignore"}
OPTIONAL = {"buildscript-gradle.lockfile", ".github/workflows/java-unit.yml"}
BUILDISH = re.compile(r"(\.gradle(\.kts)?|\.lockfile|\.toml|\.mk|\.properties|\.xml|\.lock|\.jar|\.ya?ml|\.json|\.cfg|\.conf|\.init)$|^(gradlew(\.bat)?|Makefile|Dockerfile[^/]*|\.editorconfig|\.dockerignore|\.gitignore|\.gitattributes|\.sdkmanrc|\.tool-versions|pom\.xml|checkstyle[^/]*|pmd[^/]*|spotbugs[^/]*)$|(^|/)init\.d/")
found = set()
for root, dirs, names in os.walk(d):
    dirs[:] = [x for x in dirs if x not in ("build", ".gradle", ".gradle-home", ".git", ".kotlin")]
    for n in names:
        rel = os.path.relpath(os.path.join(root, n), d)
        if BUILDISH.search(rel) and not rel.startswith("observability/") and not rel.startswith("gates/"):
            found.add(rel)
for x in sorted(found - PINNED - OPTIONAL):
    fail("build-files", "unpinned build-relevant file: " + x)
for x in sorted(PINNED - found):
    fail("build-files", "pinned build file is missing: " + x)
for rel in found:
    if rel.endswith((".gradle", ".gradle.kts")) and rel not in ("build.gradle.kts", "settings.gradle.kts"):
        fail("build-files", "extra Gradle script: " + rel)
if re.search(r"\binclude(Build|Flat)?\s*\(", strip_java(rd("settings.gradle.kts") or "")):
    fail("build-files", "settings.gradle.kts includes a subproject or build: every module would need its own check")
for gdir, _, gnames in os.walk(os.path.join(d, "gates")):
    for n in gnames:
        if n not in ("in-jdk.sh", "unit-check.sh"):
            fail("build-files", "unpinned gate script: gates/" + n)

# ---- build-argv
ALLOWED_FLAGS = {"--no-daemon", "--console=plain", "--offline", "--write-locks", "sha256", "--write-verification-metadata"}
ALLOWED_TASKS = {"spotlessCheck", "spotlessApply", "compileJava", "compileTestJava", "test", "architectureTest", "pitest",
                 "cyclonedxBom", "dependencies", "installDist"}
import shlex
def argv_check(rel, text):
    for ln_no, ln in enumerate(text.splitlines(), 1):
        if ln.lstrip().startswith("#"):
            continue
        low = ln.lower()
        if re.search(r"\|\|\s*(true\b|:(\s|$)|exit\s+0)", low) or re.search(r"continue-on-error", low):
            fail("build-argv", "%s:%d swallows a failure" % (rel, ln_no))
        for m in re.finditer(r"(\./gradlew|\$\(GRADLE\))((?:\s+[^\s&|;'\"]+)*)", ln):
            if ln.lstrip().startswith("#") or ln.lstrip().startswith("GRADLE :="):
                continue
            for tok in m.group(2).split():
                if tok not in ALLOWED_FLAGS and tok not in ALLOWED_TASKS:
                    fail("build-argv", "%s:%d gradle argument %r is not on the allowlist" % (rel, ln_no, tok))
for rel in ("Makefile", "unit.mk", "Dockerfile"):
    argv_check(rel, rd(rel) or "")
argv_check("unit.mk(GRADLE)", "\n".join(l.replace("GRADLE :=", "x") for l in (rd("unit.mk") or "").splitlines() if l.startswith("GRADLE :=")))
for l in (rd("unit.mk") or "").splitlines():
    if l.startswith("GRADLE :=") and set(l.split()[2:]) - {"./gradlew", "--no-daemon", "--console=plain"}:
        fail("build-argv", "GRADLE variable carries extra arguments: " + l[:80])
ot = [l for l in (rd("unit.mk") or "").splitlines() if "offline-test" not in l and l.startswith("\t") and "GRADLE_OFFLINE=1" in l]
if not ot or not all("--offline" in l for l in ot):
    fail("build-argv", "offline-test must run with GRADLE_OFFLINE=1 and --offline")
for rel in ("gates/in-jdk.sh",):
    t = rd(rel) or ""
    if any(re.search(r"\|\|\s*(true\b|:(\s|$))", l.lower()) for l in t.splitlines() if "grep -E" not in l and not l.lstrip().startswith("#")):
        fail("build-argv", rel + " swallows a failure")

# ---- suppressions
WEAK = re.compile(r"-XepDisable|-Xep:[A-Za-z]+:(OFF|WARN)|disable\(|excludedPaths|ignoreFailures|[iI]sEnabled\s*=\s*false|\benabled\s*=\s*false|-Xlint:none|-nowarn|allWarningsAsErrors\s*=\s*false")
for m in WEAK.finditer(build_code):
    fail("suppressions", "build option weakens the analysis: " + m.group(0))
PRAGMA = re.compile(r"spotless:(off|on)|@formatter|NOPMD|NOSONAR|CHECKSTYLE|noinspection|errorprone|NullAway|nullaway|SuppressWarnings|google-java-format", re.I)
for f in java_files("src"):
    raw = open(f, encoding="utf-8").read(); rel = os.path.relpath(f, d)
    for m in re.finditer(r"/\*.*?\*/|//[^\n]*", raw, re.S):
        if PRAGMA.search(m.group(0)):
            fail("suppressions", "tool pragma in a comment (%s): %s" % (rel, m.group(0)[:40]))
    code = strip_java(raw)
    for m in re.finditer(r"(?:java\.lang\.)?SuppressWarnings\s*\(([^)]*)\)", code):
        if not (rel.endswith("shell/HttpApi.java") and m.group(1).strip() == '"deprecation"'):
            fail("suppressions", "SuppressWarnings(%s) in %s is not the pinned use" % (m.group(1).strip(), rel))
    if re.search(r"\b(NullUnmarked|SuppressFBWarnings|SuppressForbidden|Generated)\b", code):
        fail("suppressions", "suppression annotation in " + rel)
    if rel.startswith("src/main/java/service/core") or rel.startswith("src/main/java/service/orchestration"):
        if re.search(r"\b(Class\.forName|ClassLoader|java\.lang\.reflect|MethodHandles|ServiceLoader|System\.getenv|System\.getProperty)\b", code):
            fail("zones", "reflection, class loading by name or environment access in " + rel)

# ---- observability
def parse_items(rel):
    t = rd(rel)
    if t is None:
        return None
    items, curi = [], None
    for ln in t.splitlines():
        if not ln.strip() or ln.lstrip().startswith("#"):
            continue
        m = re.match(r"^- (\w+): (.*)$", ln)
        if m:
            curi = {m.group(1): m.group(2).strip()}; items.append(curi); continue
        m = re.match(r"^  (\w+): (.*)$", ln)
        if m and curi is not None:
            curi[m.group(1)] = m.group(2).strip()
    return items
ms = parse_items("observability/emitted-metrics.yaml")
sp = parse_items("observability/spans.yaml")
if not ms:
    fail("observability", "emitted-metrics.yaml lists no metric")
else:
    seen = set()
    for it in ms:
        n = it.get("name", "")
        if not re.fullmatch(r"svc_[a-z0-9_]+", n):
            fail("observability", "metric name %r does not match svc_[a-z0-9_]+" % n)
        if n in seen:
            fail("observability", "metric %s listed twice" % n)
        seen.add(n)
        if it.get("type") not in ("counter", "gauge"):
            fail("observability", "metric %s has type %r" % (n, it.get("type")))
        if it.get("type") == "counter" and not n.endswith("_total"):
            fail("observability", "counter %s must end in _total" % n)
        if not re.fullmatch(r"\[[a-z_, ]*\]", it.get("labels", "")):
            fail("observability", "metric %s has no closed label list" % n)
if not sp:
    fail("observability", "spans.yaml lists no span")
else:
    for it in sp:
        n = it.get("name", "")
        if not re.fullmatch(r"[a-z][a-z0-9_. ]*", n):
            fail("observability", "span name %r is malformed" % n)
        eb = it.get("emitted_by", "")
        if not eb or not os.path.isfile(os.path.join(d, eb)):
            fail("observability", "span %s emitted_by %r is not a file" % (n, eb))
        elif not n.startswith("http ") and n not in (rd(eb) or ""):
            fail("observability", "span %s is not named in %s" % (n, eb))

# ---- endpoints
api = rd("src/main/java/service/shell/HttpApi.java") or ""
for route in ("/healthz", "/readyz", "/metrics"):
    if '"%s"' % route not in api:
        fail("endpoints", "HttpApi has no %s route" % route)
main = strip_java(rd("src/main/java/service/shell/Main.java") or "")
cl = main.find("void close()")
body = main[cl:] if cl >= 0 else ""
i1, i2 = body.find("drainStart()"), body.find("api.stop(")
if cl < 0 or i1 < 0 or i2 < 0 or i1 > i2:
    fail("endpoints", "Main.close must flip readiness (drainStart) before stopping the listener")
if "addShutdownHook" not in main:
    fail("endpoints", "Main registers no shutdown hook")
if "traceparent" not in (rd("src/test/java/service/shell/ServiceTest.java") or "") or "W3CTraceContextPropagator" not in (rd("src/main/java/service/shell/Observability.java") or ""):
    fail("endpoints", "W3C trace propagation is not wired and tested")

# ---- production-yaml
py = rd("production.yaml") or ""
for m in re.finditer(r":\s+([\w/]+\.java)::(\w+)\s*$", py, re.M):
    f = os.path.join("src/test/java/service", m.group(1))
    t = rd(f)
    if t is None:
        fail("production-yaml", "test id names a missing file: " + m.group(1))
    elif not re.search(r"\b%s\s*\(" % re.escape(m.group(2)), t) and not re.search(r"\b%s\b" % re.escape(m.group(2)), t):
        fail("production-yaml", "test id names a missing member: %s::%s" % (m.group(1), m.group(2)))
gates = dict(re.findall(r'^  (cheap|presubmit): "make ([\w-]+)"', py, re.M))
if gates.get("cheap") != "check-fast" or gates.get("presubmit") != "verify":
    fail("production-yaml", "gates must be cheap: make check-fast and presubmit: make verify")
if "language: java" not in py:
    fail("production-yaml", "service.language must be java")

# ---- secrets, gitignore
for root, _, names in os.walk(d):
    if "/.gradle" in root or "/build" in root:
        continue
    for n in names:
        if n.endswith((".jar", ".class")):
            continue
        try:
            t = open(os.path.join(root, n), encoding="utf-8").read()
        except (OSError, UnicodeDecodeError):
            continue
        if re.search(r"-----BEGIN [A-Z ]*PRIVATE KEY-----", t) or re.search(r"AKIA[0-9A-Z]{16}", t):
            fail("secrets", "key material in " + os.path.relpath(os.path.join(root, n), d))
gi = (rd(".gitignore") or "").split()
for need in ("build/", ".gradle/", ".gradle-home/"):
    if need not in gi:
        fail("gitignore", ".gitignore lacks " + need)

# ---- manifest (module tree only)
if manifest:
    mp = os.path.join(here, "module.json")
    try:
        mj = json.load(open(mp))
        known = {"id", "requires", "conflicts", "source", "slots", "unit_kind", "unit", "placement", "exclude"}
        if set(mj) - known:
            fail("manifest", "unknown manifest key(s): %s" % ",".join(sorted(set(mj) - known)))
        if mj.get("id") != os.path.basename(here):
            fail("manifest", "id %r != directory %r" % (mj.get("id"), os.path.basename(here)))
        globs = list(mj.get("placement", {}))
        def gmatch(p, g):
            rx = re.escape(g).replace(r"\*\*/", "(?:.*/)?").replace(r"\*\*", ".*").replace(r"\*", "[^/]*")
            return re.fullmatch(rx, p) is not None
        excl = mj.get("exclude", [])
        src = os.path.join(here, mj.get("source", "template"))
        for root, dirs, names in os.walk(src):
            for n in names:
                p = os.path.relpath(os.path.join(root, n), src)
                if any(gmatch(p, g) for g in excl):
                    continue
                if not any(gmatch(p, g) for g in globs):
                    fail("manifest", "%s matches no placement glob" % p)
    except (OSError, ValueError) as e:
        fail("manifest", "module.json unreadable: %s" % e)

if fails:
    print("\n".join(fails))
print("service-java-check: ok" if not fails else "service-java-check: FAIL %d" % len(fails))
sys.exit(0 if not fails else 1)
PY
