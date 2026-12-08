#!/usr/bin/env bash
# service-java-check.sh [--manifest] [--only RULE] [unit-dir]: hermetic static check of the Java service
# template (bash + python3, no JDK, no docker, no network, seconds). Default dir: the module's template/.
# Prints `FAIL <rule>: <why>` per violation and `service-java-check: ok|FAIL n`. Every rule PARSES its
# input (TOML, XML, the lockfile, Makefile rules, Java import and call sites, image.lock keys); an
# allowlist that does not match fails closed.
#
# WHAT THIS CHECK CANNOT CATCH (state, do not assume):
#   - a malicious dependency that is in the catalog, locked and checksummed (checksums prove the bytes did not change,
#     not that they are benign; signatures are off, see PRACTICES.md)
#   - a PR that edits this script, its pin table and the pinned files together: the pins stop drift and accident, not an
#     author who rewrites both sides; that is CODEOWNERS + branch protection on gates/, the workflow and image.lock
#     (a repository setting, not enforced by this script). In an ASSEMBLED unit gates/unit-check.sh has no module copy to
#     compare with: byte identity with scripts/service-java-check.sh is enforced only in the module tree (selftest `cmp`)
#   - a service name that occurs inside pinned infrastructure text (app, gradle, make, src): the pin fails closed
#   - `build-outputs` uses git ls-files and is skipped outside a git work tree
#   - NullAway evasions that stay inside the language (casts, requireNonNull misuse, assert, @Nullable on a parameter that is
#     then dereferenced under JSpecify rules), tests that assert nothing in the shell zone (PIT mutates core and
#     orchestration only), reflection or Runtime.exec in the shell zone
#   - semantics of dependency-block aliases: any catalog alias is accepted if it passes the other rules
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
#   pinned-infrastructure  Makefile, unit.mk, Dockerfile, gates/in-jdk.sh, the workflow, settings and gradle
#                    properties, wrapper files, image.lock and build.gradle.kts (minus its dependencies block) are
#                    PINNED by sha256 (slot token normalised): any edit fails; `--repin` rewrites the table
#   dependencies-block  the dependencies { } block holds only implementation/testImplementation/testRuntimeOnly/
#                    errorprone lines naming a libs.<alias>
#   build-outputs    no tracked file under build/, .gradle/, .gradle-home/, .kotlin/ (git ls-files; skipped outside git);
#                    no generated-code directory under src, no @Generated / generated-by marker in a source
#   ascii            every text file of the unit is printable ASCII (no unicode spellings of anything)
#   workflow-paths   the workflow `paths` filters cover every pinned build file and agree between triggers; the workflow defines no `schedule:`/`cron:` (no scheduled workflows)
#   build-files      the build-relevant files found by WALKING the unit equal a pinned list; any extra build,
#                    settings, init, catalog, lock, wrapper or CI file, or a settings include(), fails
#   build-argv       every ./gradlew / $(GRADLE) invocation in Makefile, unit.mk, Dockerfile is parsed into argv
#                    and matched against a pinned flag + task allowlist (no -D/-P/-x/--no-verify/--init-script ...);
#                    no `|| true`, `|| :`; offline-test keeps --offline
#   suppressions     SuppressWarnings (only the one pinned use), NullUnmarked, tool pragmas in comments, and
#                    analysis-weakening build options are refused after stripping comments
#   observability    spans.yaml and emitted-metrics.yaml parse, names follow the grammar, emitted_by files exist
#   alert-rules      observability/alerts/<name>.rules.yml + its promtool test, RUNBOOK.md headings, image.lock pin, README table and required-metrics list, and emitted-metrics.yaml agree
#   endpoints        /healthz /readyz /metrics routes exist; drain flips readiness before the listener stops
#   production-yaml  every `file::method` test id names a real test file and method; gates are the Makefile targets
#   readable         a symlink (file or directory), a special file or a file that is not UTF-8 FAILS (never skipped)
#   closed-world     every file is pinned, parsed (sources under the three zones, tests, docs, observability and registries
#                    yaml) or refused by name; a tracked file under a skipped directory (build, .gradle, out, bin, ...) fails;
#                    nested Gradle/JVM convention files and any jar or class are named as such
#   ancestors        monorepo layout: settings/build/init scripts, gradle.properties, lombok.config, .gradle/ and init.d
#                    between the unit and the repository root (walking past a .git FILE) fail; so does a GRADLE_USER_HOME
#                    that holds gradle.properties or an init script (only when the variable is set)
#   test-sources     test code may not exit, halt, register a shutdown hook, skip (@Disabled, Assumptions, @Enabled*,
#                    @DisabledIf*, @Tag), or hold cited tests in an abstract class; a test production.yaml cites must be a
#                    real @Test / @ParameterizedTest + source / @Property / @ArchTest; both test tasks fail on zero tests
#   test-reports     (--test-reports, after the Gradle run) the runner's XML: tests > 0, failures = errors = skipped = 0 per
#                    task, and every cited test appears by name
#   core-purity      text allowlist for src/main/java/service/core (imports, qualified names, java.lang identifiers, clocks,
#                    reflection, static mutable state). ArchUnit's CorePurity rules are the same allowlist over BYTECODE (every
#                    dependency type, call targets, static fields) and are the real parser; this rule is the early gate, and
#                    it checks that the two allowlists stay free of System/Runtime/Thread/Clock-class names. Planted-violation
#                    fixtures for twelve families must exist and be asserted by PurityNegativeTest
#   repositories     only mavenCentral() and gradlePluginPortal(); no mavenLocal/flatDir/http/ivy, no substitution,
#                    resolutionStrategy, includeBuild or init script anywhere in the build files
#   lock-reach       a locked group must be declared or in the recorded transitive closure; a declared artifact is locked at
#                    its declared (or forced) version; every locked version has a sha256 in verification-metadata.xml; no locked version, and no component of
#                    verification-metadata.xml, is on security/known-bad-versions.tsv (a dated in-repo floor of versions with a known advisory, not an audit)
#                    the unit.mk audit recipe generates the JAR component list from verification-metadata.xml (gates/audit-components.py, pinned; the selftest proves it lists exactly
#                    those components) and scans it with the locks, so tool classpaths that cannot be locked are audited too
#   base-ref         the workflow runs the BASE ref's gates/base-check.sh on pull_request; the README names what protects the gates
#   service-name     rootProject.name is lowercase kebab-case; pins normalise only the slot's own contexts so a name such as
#                    app or gradle gives a green unit
#   secrets          no private key material in the tree
#   gitignore        build outputs are ignored
#   manifest         (--manifest only) module.json: id == directory, every template file matches a placement glob
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
manifest=0; only=""; dir=""; repin=0; reports=0; expected=""; snapshot=""; split=""; split_rest=""; split_table=""; canary_mode=""; canary_arg=""; results=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --manifest) manifest=1; shift ;;
    --repin) repin=1; shift ;;
    --test-reports) reports=1; shift ;;
    --expected) [ "$#" -ge 2 ] || exit 2; expected="$2"; shift 2 ;;
    --results) [ "$#" -ge 2 ] || exit 2; results="$2"; shift 2 ;;
    --snapshot) [ "$#" -ge 2 ] || exit 2; snapshot="$2"; shift 2 ;;
    --canary) [ "$#" -ge 2 ] || exit 2; canary_mode="run"; canary_arg="$2"; shift 2 ;;
    --canary-patch) [ "$#" -ge 2 ] || exit 2; canary_mode="patch"; canary_arg="$2"; shift 2 ;;
    --canary-verdict) [ "$#" -ge 2 ] || exit 2; canary_mode="verdict"; canary_arg="$2"; shift 2 ;;
    --split) [ "$#" -ge 4 ] || exit 2; split="$2"; split_rest="$3"; split_table="$4"; shift 4 ;;
    --only) [ "$#" -ge 2 ] || { echo "usage: service-java-check.sh [--manifest] [--only RULE] [unit-dir]" >&2; exit 2; }; only="$2"; shift 2 ;;
    -*) echo "usage: service-java-check.sh [--manifest] [--only RULE] [unit-dir]" >&2; exit 2 ;;
    *) dir="$1"; shift ;;
  esac
done
if [ -n "$dir" ]; then d="$dir"; elif [ -d "$here/template" ]; then d="$here/template"; else d="$here"; fi
exec python3 -I -B - "$d" "$manifest" "$only" "$here" "$repin" "${BASH_SOURCE[0]}" "$reports" "$expected" "$snapshot" "$split" "$split_rest" "$split_table" "$canary_mode" "$canary_arg" "$results" <<'PY'
import fnmatch, hashlib, json, os, re, sys, tomllib
import xml.etree.ElementTree as ET

d, manifest, only, here = sys.argv[1], sys.argv[2] == "1", sys.argv[3], sys.argv[4]
only0 = only
RAN = set()
RAN_END = set()  # second marker per rule, recorded at the END of its section (reached-the-bottom)
repin, selfpath, reports = sys.argv[5] == "1", os.path.abspath(sys.argv[6]), sys.argv[7] == "1"
expected_f, snapshot_d, split_f, split_rest, split_table = sys.argv[8:13]
canary_mode, canary_arg, results_d = sys.argv[13:16]
fails = []
RULES = ["files", "wrapper-pin", "exact-pins", "build-no-version", "locking", "verification", "toolchain",
         "image-digest", "dockerfile", "targets", "static-analysis", "forbidden-deps", "zones", "arch-test",
         "env-one-place", "pinned-infrastructure", "dependencies-block", "build-outputs", "ascii", "workflow-paths", "build-files", "build-argv", "suppressions", "self-count", "canary", "packages", "gradle-shape", "main-purity", "base-split", "readable", "closed-world", "ancestors", "test-sources", "test-reports", "core-purity", "repositories", "lock-reach", "base-ref", "service-name", "observability", "alert-rules", "endpoints", "production-yaml", "secrets", "gitignore", "manifest"]
if only and only not in RULES:
    print("unknown rule: " + only, file=sys.stderr); sys.exit(2)

def fail(rule, why):
    if not only or only == rule:
        fails.append("FAIL %s: %s" % (rule, why))

def isreg(p):
    return os.path.isfile(p) and not os.path.islink(p)  # a fifo or a link is never opened (it would block or escape)

def rd(rel):
    if not isreg(os.path.join(d, rel)):
        return None
    try:
        with open(os.path.join(d, rel), encoding="utf-8") as f:
            return f.read()
    except (OSError, UnicodeDecodeError):
        return None

LEX = re.compile(r'"""(?:\\.|[^\\])*?"""|"(?:\\.|[^"\\\n])*"|\'(?:\\.|[^\'\\\n])*\'|//[^\n]*|/\*.*?\*/', re.S)
def _lex(s, keep_strings):
    # one pass: a comment marker inside a string and a quote inside a comment are each seen for what they are
    def f(m):
        t = m.group(0)
        if t.startswith("//") or t.startswith("/*"):
            return " " * len(t) if "\n" not in t else re.sub(r"[^\n]", " ", t)
        return t if keep_strings else (t[0] + t[0] if t[0] != "'" else "' '")
    return LEX.sub(f, s)

def strip_java(s):
    # drop comments (strings kept) so a call site in a comment does not count
    return _lex(s, True)

def strip_java_strings(s):
    return _lex(s, False)

def split_script(path):
    """The ONE parser of the pin table: the loader's rule, the repin and the base-ref comparison all use it."""
    try:
        lines = open(path, encoding="utf-8").read().split("\n")
    except (OSError, UnicodeDecodeError):
        return None, None, "unreadable"
    b = [i for i, l in enumerate(lines) if l == "# BEGIN PINS"]
    e = [i for i, l in enumerate(lines) if l == "# END PINS"]
    if len(b) != 1 or len(e) != 1 or b[0] >= e[0]:
        return None, None, "exactly one `# BEGIN PINS` ... `# END PINS` pair is required (found %d and %d)" % (len(b), len(e))
    body = lines[b[0] + 1:e[0]]
    if len(body) < 2 or body[0] != "PINS = {" or body[-1] != "}":
        return None, None, "the table body must be `PINS = {` ... `}`"
    rows = body[1:-1]
    keys = []
    for r in rows:
        m = re.fullmatch(r'    "([\w./-]+)": "([0-9a-f]{64})",', r)
        if not m:
            return None, None, "a table row is outside the grammar `    \"path\": \"<64 hex>\",`: " + r[:60]
        keys.append(m.group(1))
    if keys != sorted(set(keys)):
        return None, None, "table rows must be unique and sorted"
    return "\n".join(lines[:b[0]] + lines[e[0] + 1:]), "\n".join(rows) + "\n", None
if split_f:
    only = "base-split"
    rest_t, table_t, err = split_script(split_f)
    if err:
        fail("base-split", "%s: %s" % (split_f, err))
    else:
        open(split_rest, "w").write(rest_t); open(split_table, "w").write(table_t)
    if fails:
        print("\n".join(fails))
    sys.exit(1 if fails else 0)

def java_files(sub):
    out = []
    for root, _, names in os.walk(os.path.join(d, sub)):
        for n in sorted(names):
            if n.endswith(".java") and isreg(os.path.join(root, n)):
                out.append(os.path.join(root, n))
    return sorted(out)


def expected_tests():
    """(class, method) of every test the runner must execute, parsed from the test sources; also returns misplaced ones."""
    out, nested = set(), []
    for f in java_files("src/test/java"):
        rel = os.path.relpath(f, os.path.join(d, "src/test/java"))[:-5]
        code = strip_java_strings(open(f, encoding="utf-8", errors="replace").read())
        if re.search(r"\babstract\s+class\b", code):
            continue
        depth_at, dd = [], 0
        for ch in code:
            depth_at.append(dd)
            dd += (ch == "{") - (ch == "}")
        for m in re.finditer(r"((?:@[\w.]+(?:\([^)]*\))?\s*)+)(?:public\s+|protected\s+|private\s+|static\s+|final\s+)*[\w<>\[\], ?.]+\s+(\w+)\s*[(=]", code):
            if re.search(r"@(?:\w+\.)*(Test|ParameterizedTest|Property|ArchTest)\b", m.group(1)):
                if depth_at[m.start()] == 1:
                    out.add((rel.replace("/", "."), m.group(2)))
                else:
                    nested.append((rel, m.group(2)))
    return out, nested
if snapshot_d:
    import shutil
    ex, _nested = expected_tests()
    shutil.copyfile(selfpath, os.path.join(snapshot_d, "unit-check.sh"))
    shutil.copyfile(os.path.join(d, "gates/in-jdk.sh"), os.path.join(snapshot_d, "in-jdk.sh"))
    os.chmod(os.path.join(snapshot_d, "unit-check.sh"), 0o755)
    open(os.path.join(snapshot_d, "expected.txt"), "w").write("".join("%s %s\n" % t for t in sorted(ex)))
    print("snapshot: %d expected tests, gate copied to %s" % (len(ex), snapshot_d)); sys.exit(0)

# ---- canary: the suite must be able to FAIL (a hollow or forging suite stays green on a behaviour-changing edit)
RAN.add("canary")
CANARY_FILE = "src/main/java/service/core/Ledger.java"
CANARY_OLD = "      next = balance + event.amount();"
CANARY_NEW = "      next = balance - event.amount();"
def canary_patch(dd):
    fp = os.path.join(dd, CANARY_FILE)
    try:
        t = open(fp, encoding="utf-8").read()
    except OSError:
        return "canary: %s is missing" % CANARY_FILE
    if t.count(CANARY_OLD) != 1:
        return "canary: the fixed edit did not apply (anchor found %d times in %s)" % (t.count(CANARY_OLD), CANARY_FILE)
    open(fp, "w", encoding="utf-8").write(t.replace(CANARY_OLD, CANARY_NEW, 1))
    return None
def canary_verdict(dd):
    rdir = os.path.join(dd, "build/test-results/test")
    bad, total = 0, 0
    for x in (sorted(os.listdir(rdir)) if os.path.isdir(rdir) else []):
        if x.startswith("TEST-") and x.endswith(".xml"):
            try:
                r = ET.parse(os.path.join(rdir, x)).getroot()
            except ET.ParseError:
                continue
            total += int(r.get("tests", "0") or 0); bad += int(r.get("failures", "0") or 0) + int(r.get("errors", "0") or 0)
    if bad < 1:
        return "the test run cannot fail: with a fixed behaviour-changing edit in the core, %d tests ran and none failed (a hollow suite, or one that forges its verdict)" % total
    return None
if canary_mode:
    only = "canary"
    if canary_mode == "patch":
        e = canary_patch(canary_arg)
    elif canary_mode == "verdict":
        e = canary_verdict(canary_arg)
    else:
        import shutil, subprocess, time
        can = os.path.join(canary_arg, "canary")
        shutil.copytree(d, can, symlinks=True, ignore=shutil.ignore_patterns("build", ".gradle", ".gradle-home", ".git", ".kotlin"))
        pre = subprocess.run([os.path.join(canary_arg, "unit-check.sh"), can], capture_output=True, text=True)
        e = None
        if pre.returncode != 0:
            e = "the tree no longer passes its own gate after the test run: " + (pre.stdout.strip().splitlines() or ["?"])[0][:200]
        if e is None:
            shutil.copyfile(os.path.join(canary_arg, "in-jdk.sh"), os.path.join(can, "gates/in-jdk.sh"))
            e = canary_patch(can)
        if e is None:
            env = dict(os.environ); env.setdefault("GRADLE_HOME_DIR", os.path.join(os.path.abspath(d), ".gradle-home")); env.pop("IN_JDK_RO", None); env["GRADLE_OFFLINE"] = "1"
            # compiled classes are read-only in the test invocation: the canary compiles its patched copy first (no test code runs)
            cg = subprocess.run([os.path.join(can, "gates/in-jdk.sh"), "./gradlew", "--no-daemon", "--console=plain", "testClasses"], cwd=can, env=env, capture_output=True, text=True)
            env["IN_JDK_RO"] = "1"
            t0 = time.time()
            g = subprocess.run([os.path.join(can, "gates/in-jdk.sh"), "./gradlew", "--no-daemon", "--console=plain", "test"], cwd=can, env=env, capture_output=True, text=True)
            wall = time.time() - t0
            e = "the canary copy does not compile: " + ((cg.stdout + cg.stderr).strip().splitlines() or ["?"])[-1][:200] if cg.returncode != 0 else canary_verdict(can)
            if e is None and g.returncode == 0:
                e = "the test run cannot fail: gradle exited 0 on the canary"
            if e is None:
                print("canary: the patched copy failed as required (%.0f s)" % wall)
    if e:
        fail("canary", e)
    if fails:
        print("\n".join(fails))
    print("service-java-check: canary ok" if not fails else "service-java-check: FAIL %d" % len(fails))
    sys.exit(1 if fails else 0)

if reports:
    # ---- test-reports (mode --test-reports): assert the RUNNER's totals from its XML, not the exit code alone
    only = "test-reports"
    cited_m = [(f, m) for f, ms in re.findall(r":\s+([\w/]+\.java)::(\w+)\s*$", rd("production.yaml") or "", re.M) for m in [ms]]
    seen_names = set()
    seen_keys = set()
    for task in ("test", "architectureTest"):
        rdir = os.path.join(results_d, task) if results_d else os.path.join(d, "build/test-results", task)
        xmls = sorted(x for x in (os.listdir(rdir) if os.path.isdir(rdir) else []) if x.startswith("TEST-") and x.endswith(".xml"))
        if not xmls:
            fail("test-reports", "no TEST-*.xml for task %s in the copied results: the task did not run, or ran nothing" % task); continue
        tot = {"tests": 0, "failures": 0, "errors": 0, "skipped": 0}
        for x in xmls:
            try:
                r = ET.parse(os.path.join(rdir, x)).getroot()
            except ET.ParseError:
                fail("test-reports", "%s/%s does not parse" % (task, x)); continue
            for k in tot:
                tot[k] += int(r.get(k, "0") or 0)
            for tc in r.iter("testcase"):
                seen_names.add(tc.get("name", ""))
                mm = re.match(r"\w+", tc.get("name", ""))
                seen_keys.add(((tc.get("classname") or "").split("$")[0], mm.group(0) if mm else ""))
        if tot["tests"] <= 0:
            fail("test-reports", "%s discovered zero tests" % task)
        for k in ("failures", "errors", "skipped"):
            if tot[k]:
                fail("test-reports", "%s reports %d %s" % (task, tot[k], k))
    if expected_f:
        try:
            want = {tuple(l.split(" ", 1)) for l in open(expected_f).read().splitlines() if l}
        except OSError:
            want = None
        if not want:
            fail("test-reports", "the expected-test snapshot is missing or empty: it is taken BEFORE the run, from the sources")
        else:
            for k in sorted(want - seen_keys):
                fail("test-reports", "expected test %s.%s did not report: skipped, aborted, never discovered or the run died" % k)
            for k in sorted(seen_keys - want):
                fail("test-reports", "the runner reported %s.%s, which the pre-run sources do not declare (a forged or generated test)" % k)
    for f, mname in cited_m:
        if not any(n == mname or n.startswith(mname + "(") or n.startswith(mname + " ") or mname in n for n in seen_names):
            fail("test-reports", "the cited test %s::%s does not appear in the runner's reports (it did not run)" % (f, mname))
    if fails:
        print("\n".join(fails))
    print("service-java-check: test-reports ok" if not fails else "service-java-check: FAIL %d" % len(fails))
    sys.exit(0 if not fails else 1)

SKIPDIRS = {"build", ".gradle", ".gradle-home", ".kotlin", "out", "bin", "target", ".idea", ".cache", "caches", "reports", ".git"}
REQUIRED = ["build.gradle.kts", "settings.gradle.kts", "gradle.properties", "gradle/libs.versions.toml",
            "gradle.lockfile", "gradle/verification-metadata.xml", "gradle/wrapper/gradle-wrapper.jar",
            "gradle/wrapper/gradle-wrapper.properties", "gradlew", "gradlew.bat", "buildscript-gradle.lockfile", "image.lock", "Dockerfile", "Makefile",
            "unit.mk", "production.yaml", "README.md", ".gitignore", ".dockerignore", ".editorconfig",
            "gates/in-jdk.sh", "gates/audit.sh", "gates/audit-components.py", "gates/unit-check.sh", "observability/spans.yaml",
            "observability/alerts/java.rules.yml", "observability/alerts/java.rules.test.yml", "observability/RUNBOOK.md", "observability/image.lock", "observability/emitted-metrics.yaml", "security/known-bad-versions.tsv", "src/main/java/service/shell/Main.java",
            "src/main/java/service/shell/Config.java", "src/main/java/service/shell/HttpApi.java",
            "src/test/java/service/architecture/ArchitectureTest.java"]
RAN.add("files")
for r in REQUIRED:
    if not os.path.isfile(os.path.join(d, r)):
        fail("files", "missing " + r)

RAN_END.add("files")
# ---- image.lock is DATA: KEY=value lines, each key once
RAN.add("image-digest")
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

RAN_END.add("image-digest")
# ---- wrapper-pin
RAN.add("wrapper-pin")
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

RAN_END.add("wrapper-pin")
# ---- exact-pins: the version catalog
RAN.add("exact-pins")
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

RAN_END.add("exact-pins")
# ---- build-no-version
RAN.add("build-no-version")
build = rd("build.gradle.kts") or ""
build_code = strip_java(build)
for m in re.finditer(r'"([\w.\-]+:[\w.\-]+:[^"]+)"', build_code):
    fail("build-no-version", "coordinate with a version in the build file: " + m.group(1)[:60])
for pat, why in ((r"mavenLocal", "mavenLocal() repository"), (r"http://", "plain-http repository"),
                 (r"latest\.(release|integration)", "dynamic latest.* version"), (r"SNAPSHOT", "SNAPSHOT version"),
                 (r'"\s*[\d.]*\+\s*"', "dynamic + version")):
    if re.search(pat, build_code) or re.search(pat, rd("settings.gradle.kts") or ""):
        fail("build-no-version", why)

RAN_END.add("build-no-version")
# ---- locking
RAN.add("locking")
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

RAN_END.add("locking")
# ---- verification
RAN.add("verification")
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
        if conf is not None and any(find(conf, t) is not None for t in ("trusted-artifacts", "ignored-keys", "trusted-keys", "trusted-key")):
            fail("verification", "trusted-artifacts / trusted-keys / ignored-keys are refused: every artifact is checksum-verified")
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

RAN_END.add("verification")
# ---- toolchain
RAN.add("toolchain")
if not re.search(r"JavaLanguageVersion\.of\(25\)", build_code):
    fail("toolchain", "build.gradle.kts must pin JavaLanguageVersion.of(25)")
if not lock.get("JDK_IMAGE", "").startswith("eclipse-temurin:25-"):
    fail("toolchain", "JDK_IMAGE must be an eclipse-temurin:25-* image")

RAN_END.add("toolchain")
# ---- dockerfile
RAN.add("dockerfile")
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

RAN_END.add("dockerfile")
# ---- targets: parse make rules (Makefile + unit.mk)
RAN.add("targets")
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
    gtoks = set()
    for seg in rec.split(";"):
        if "gradlew" in seg:
            gtoks |= set(seg.split())
    for tok in ("spotlessCheck", "test", "architectureTest"):
        if tok not in gtoks:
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

RAN_END.add("targets")
# ---- gradle-shape: the order contributor code runs in, and what runs in the purity invocation
RAN.add("gradle-shape")
_mk = rd("Makefile") or ""
_m = re.search(r"^check-fast:.*?(?=^\S)", _mk, re.M | re.S)
_rec = _m.group(0) if _m else ""
_segs = [x for x in _rec.split(";") if "gradlew" in x]
RULE_CLASSES = ["ArchitectureTest", "CorePurity", "PurityNegativeTest", "TestPurity", "TestPurityTest"]
if len(_segs) != 2:
    fail("gradle-shape", "check-fast must run exactly two Gradle invocations (purity first, contributor tests second), found %d" % len(_segs))
else:
    t1, t2 = _segs[0].split(), _segs[1].split()
    if "architectureTest" not in t1 or "test" in t1:
        fail("gradle-shape", "the FIRST Gradle invocation must run architectureTest and not test: the purity rules judge the compiled test classes before any contributor test runs")
    if "test" not in t2 or "architectureTest" in t2:
        fail("gradle-shape", "the SECOND Gradle invocation must run test and not architectureTest")
    if "IN_JDK_RO=1" not in t2:
        fail("gradle-shape", "the invocation that runs contributor tests must set IN_JDK_RO=1 (read-only unit, throwaway Gradle home)")
    if "IN_JDK_RO" in "".join(t1):
        fail("gradle-shape", "the purity invocation must not be the read-only one: it warms the real Gradle home")
    _ia = _rec.find("results/architectureTest")
    _ib = _rec.find("IN_JDK_RO=1")
    if _ia < 0 or _ib < 0 or _ia > _ib:
        fail("gradle-shape", "the purity results must be copied out of the unit BEFORE the contributor tests run")
    if "--results" not in _rec:
        fail("gradle-shape", "check-fast must give --results (the copied reports) to the verdict step: it may not read the tree's build/test-results")
    for _i, _t in ((1, t1), (2, t2)):
        if "GRADLE_OFFLINE=1" not in _t:
            fail("gradle-shape", "Gradle invocation %d of check-fast must set GRADLE_OFFLINE=1: gates/in-jdk.sh then runs the container with --network none, so no flag Gradle is given can reopen the network" % _i)
        if "--offline" not in _t:
            fail("gradle-shape", "Gradle invocation %d of check-fast must run --offline (a cold cache is `make deps`' job, online and before; nothing the build or a test does may fetch code)" % _i)
if "make deps" not in _rec or "caches/modules-2/files-2.1" not in _rec:
    fail("gradle-shape", "check-fast must refuse a cold dependency cache with the instruction to run `make deps` (it runs --offline)")
_bg = strip_java(rd("build.gradle.kts") or "")
# layer 1 of the threat model (load-bearing): the contributor-test JVM resolves ONLY these modules, so jdk.jshell, jdk.attach,
# jdk.jdi, java.compiler, jdk.compiler, java.management, jdk.management.agent and java.instrument cannot be resolved by any test.
TEST_JVM_MODULES = {"java.base", "java.logging", "java.net.http", "jdk.httpserver", "java.xml", "java.naming", "jdk.unsupported", "jdk.crypto.ec"}
_tt = re.search(r'tasks\.test\s*\{(.*?)\n\}', _bg, re.S)
_ttb = _tt.group(1) if _tt else ""
_lm = re.findall(r'"--limit-modules=([^"]*)"', _ttb)
if len(_lm) != 1 or len(re.findall(r'limit-modules', _ttb)) != 1:
    fail("gradle-shape", "the test task must pass exactly one --limit-modules=... to the contributor-test JVM (a closed module world: jshell, attach, jdi, compiler, management and instrument unresolvable)")
else:
    _mods = [x for x in _lm[0].split(",") if x]
    if "java.base" not in _mods:
        fail("gradle-shape", "--limit-modules of the test task must name java.base")
    for _mm in _mods:
        if _mm not in TEST_JVM_MODULES:
            fail("gradle-shape", "--limit-modules of the test task names %s, which is not on the pinned list (%s)" % (_mm, ", ".join(sorted(TEST_JVM_MODULES))))
if "-XX:+DisableAttachMechanism" not in _ttb:
    fail("gradle-shape", "the test task must pass -XX:+DisableAttachMechanism (no tool can attach to the test JVM)")
_am0 = re.search(r'tasks\.register\("architectureTest".*', _bg, re.S)
if "-XX:+DisableAttachMechanism" not in (_am0.group(0) if _am0 else ""):
    fail("gradle-shape", "the architectureTest task must pass -XX:+DisableAttachMechanism")
if re.search(r'EnableDynamicAgentLoading|-javaagent|-agentlib|-agentpath|--add-modules|--add-opens|--add-exports|--add-reads|--patch-module|--upgrade-module-path|--module-path|-Xbootclasspath|-Djava\.security|-Djdk\.attach|-XX:[+-]?(?!DisableAttachMechanism)\w*Attach|-XX:Flags|-XX:Arguments|JAVA_TOOL_OPTIONS|JDK_JAVA_OPTIONS', _bg):
    fail("gradle-shape", "build.gradle.kts passes a JVM flag that opens the module world or loads an agent (dynamic agent loading, -javaagent, --add-modules/opens/exports, --patch-module, ...)")
_am = re.search(r'tasks\.register\("architectureTest".*', _bg, re.S)
_inc = re.findall(r'includeTestsMatching\("([^"]*)"\)', _am.group(0)) if _am else []
if sorted(_inc) != sorted("service.architecture." + c for c in RULE_CLASSES):
    fail("gradle-shape", "architectureTest must run exactly the five pinned rule classes by fully-qualified name, found %s" % _inc)
if not re.search(r'exclude\("service/architecture/\*\*"\)', _bg):
    fail("gradle-shape", 'the test task must exclude service/architecture/** (contributor tests run only in the read-only invocation)')
for f in java_files("src/test/java/service/architecture"):
    if os.path.basename(f)[:-5] not in RULE_CLASSES:
        fail("gradle-shape", "%s is in the architecture zone but is not one of the five pinned rule classes (it would run nowhere or run unjudged)" % os.path.relpath(f, d))
_ij = rd("gates/in-jdk.sh") or ""
_wi, _gi = _rec.find("rm -rf $(UNIT_DIR)build $(UNIT_DIR).gradle"), _rec.find("gradlew")
if _wi < 0 or (_gi >= 0 and _wi > _gi):
    fail("gradle-shape", "check-fast must wipe build/ and .gradle/ before the first Gradle invocation (a local re-run starts from sources)")
if 'for sub in classes resources generated libs' not in _ij or '"$unit/build/$sub:/work/build/$sub:ro"' not in _ij:
    fail("gradle-shape", "gates/in-jdk.sh must mount build/classes, build/resources, build/generated and build/libs read-only in the contributor-test invocation")
for tok in ('--tmpfs "/work:exec,mode=0777,size=64m"', '"$unit/$e:/work/$e:ro"', '"$unit/build:/work/build"', '"$unit/.gradle:/work/.gradle"', '--exclude=./caches/modules-2 --exclude=./wrapper/dists', '"$ghrun:/gradle-home"',
            'GRADLE_RO_DEP_CACHE=/ro-dep -v "$gh/caches/modules-2:/ro-dep/modules-2:ro"', '-v "$rodist:/gradle-home/$rel:ro"'):
    if tok not in _ij:
        fail("gradle-shape", "gates/in-jdk.sh lost its read-only mode (%s missing)" % tok)

if 'if [ "${GRADLE_OFFLINE:-0}" = 1 ] || [ "${IN_JDK_RO:-0}" = 1 ]; then net=(--network none); fi' not in _ij:
    fail("gradle-shape", "gates/in-jdk.sh must run the container with --network none whenever GRADLE_OFFLINE=1 or IN_JDK_RO=1 (the network cut is the container's, not a Gradle flag)")
if 'trap \'cleanup_cid; [ -z "$ghrun" ] || { chmod -R u+w "$ghrun" 2>/dev/null || true; rm -rf "$ghrun" 2>/dev/null || { /bin/sleep 3; rm -rf "$ghrun" 2>/dev/null || echo "in-jdk: could not remove $ghrun" >&2; }; }\' EXIT' not in _ij or "\n\"${cmd[@]}\" <&0 &\nchild=$!\ntrap 'fwd TERM 143' TERM\ntrap 'fwd TERM 130' INT\nrc=0; wait \"$child\" || rc=$?\nexit \"$rc\"" not in _ij or 'kill -"$1" "$child"' not in _ij or "trap 'exit 130' INT TERM" not in _ij:
    fail("gradle-shape", "gates/in-jdk.sh must remove its throwaway Gradle home on every exit (EXIT trap, and a failing container run must not skip it)")
# container cleanup, on the real wrapper text: every `docker run` in the gates carries a --cidfile whose path lies under no -v/--mount source (a
# container could write another container's id there), and the only `docker rm` is `docker rm -f "$id"` of the id read from that file (validated as
# 64 hex digits first); no other command removes a docker object (by name it could be someone else's)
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
for _grel in sorted(os.path.join("gates", n) for n in (os.listdir(os.path.join(d, "gates")) if os.path.isdir(os.path.join(d, "gates")) else []) if n.endswith(".sh") and n != "unit-check.sh"):
    _gt = "\n".join(l for l in (rd(_grel) or "").splitlines() if not l.lstrip().startswith("#"))
    _gtj = re.sub(r"\\\n[ \t]*", " ", _gt)
    _mnt = set(re.findall(r'(?:-v|--mount)[ =]+"?\$\{?(\w+)', _gt))
    for _m in re.finditer(_DRUN, _gtj):
        _stmt = _gtj[_m.start():]
        _e = re.search(r"\n(?=[^ \t])", _stmt)
        _stmt = _stmt[:_e.start()] if _e else _stmt
        _cf = re.findall(r'--cidfile[ =]+"?\$\{?(\w+)', _stmt)
        if "compose" in _m.group(0):
            fail("gradle-shape", _grel + ": a `docker compose run` can never comply: it has no way to record its container id, so nothing could remove it by id; use `docker run --cidfile`")
        if not _cf:
            fail("gradle-shape", _grel + ": a `docker run` without --cidfile (a timeout or a signal would leave its container running)")
        for _v in _cf:
            if _v in _mnt or _v in ("unit", "gh", "ghrun", "home", "work", "src"):
                fail("gradle-shape", _grel + ": the --cidfile path is under a mounted directory ($" + _v + "): code in a container could write another container's id there")
    for _m in re.finditer(_DK + r"\s+(?:container\s+|image\s+|volume\s+|network\s+|system\s+)?(rm|rmi|kill|stop|prune|pause)\b[^\n]*", _gtj):
        if _m.group(0).split("&&")[0].split(";")[0].strip() != 'docker rm -f "$id" >/dev/null 2>&1':
            fail("gradle-shape", _grel + ": `" + _m.group(0)[:60] + "` removes a docker object other than the id read from its own --cidfile")
    if re.search(r"docker rm\b", _gt) and not re.search(r'\[\[ \$id =~ \^\[0-9a-f\]\{64\}\$ \]\]', _gt):
        fail("gradle-shape", _grel + ": `docker rm` without the one-line 64-hex validation of the id read from the cidfile")
    if _grel == "gates/audit.sh" and ("trap cleanup_cid EXIT" not in _gt or "\"${cmd[@]}\" <&0 &\nchild=$!\ntrap 'fwd TERM 143' TERM\ntrap 'fwd TERM 130' INT\nrc=0; wait \"$child\" || rc=$?\nexit \"$rc\"" not in _gt
                                or 'kill -"$1" "$child"' not in _gt or 'timeout "${AUDIT_TIMEOUT' not in _gt or ':/src:ro"' not in _gt or "trap 'exit \"$2\"' TERM INT" not in _gt):
        fail("gradle-shape", "gates/audit.sh does not remove its scanner container on every exit (EXIT trap, the client in the background with its signal forwarded, an inner timeout, the unit mounted read-only)")
# a `docker run` in a make recipe has no cleanup and no signal forwarding: containers run only through a gates/*.sh script that removes its own by id
for _mk in ("Makefile", "unit.mk"):
    for _mn, _ml in _logical(rd(_mk) or ""):
        if not _ml.lstrip().startswith("#") and re.search(_DRUN, _ml):
            fail("gradle-shape", "%s:%d: a `docker run` in a make recipe (no cidfile, no cleanup, no signal forwarding): run containers only through a gates/*.sh script that removes its own container by id" % (_mk, _mn))

MAIN_LANG_DENY = {"Runtime", "Process", "ProcessBuilder", "ProcessHandle", "ClassLoader", "SecurityManager", "Compiler", "Module", "ModuleLayer", "StackWalker", "ScopedValue"}
MAIN_UTIL_DENY = {"ServiceLoader", "Scanner", "Formatter", "Formattable", "ResourceBundle", "PropertyResourceBundle", "ListResourceBundle", "Properties"}
MAIN_NAMED_OK = {"java.io.IOException", "java.io.UncheckedIOException", "java.io.OutputStream", "java.io.PrintStream", "java.net.InetSocketAddress", "java.net.URI"}
MAIN_PKG_PREFIX = ("java.time", "java.math", "java.util.regex", "java.util.function", "java.util.stream", "java.util.concurrent", "java.nio.charset",
                   "java.lang.annotation", "java.lang.runtime", "io.opentelemetry.api", "io.opentelemetry.context", "io.opentelemetry.sdk.trace",
                   "io.opentelemetry.exporter.otlp.trace", "io.micrometer.core.instrument", "io.micrometer.prometheusmetrics",
                   "io.prometheus.metrics.core.metrics", "io.prometheus.metrics.model", "org.jspecify.annotations")
MAIN_PKG_EXACT = {"com.sun.net.httpserver", "io.opentelemetry.sdk"}
def main_name_ok(name, pinned_main):
    """The text mirror of TestPurity.mainAllowed: package = the leading lower-case segments, class = the first capitalised one."""
    parts = name.split(".")
    i = next((k for k, x in enumerate(parts) if x[:1].isupper()), None)
    pkg = ".".join(parts[:i]) if i is not None else name
    cls = parts[i].split("$")[0] if i is not None else None
    if pkg == "service" or pkg.startswith("service."):
        return True
    if pkg in MAIN_PKG_EXACT:
        return True
    if pkg == "java.lang":
        return cls is not None and (cls not in MAIN_LANG_DENY or (cls == "Runtime" and pinned_main))
    if pkg in ("java.io", "java.net"):
        return cls is not None and (pkg + "." + cls) in MAIN_NAMED_OK
    if pkg == "java.util":
        return cls is not None and cls not in MAIN_UTIL_DENY
    return any(pkg == q or pkg.startswith(q + ".") for q in MAIN_PKG_PREFIX)

RAN_END.add("gradle-shape")
# ---- main-purity: main code writes no files, spawns nothing, never exits, except the named classes that must
RAN.add("main-purity")
MAIN_HALT_OK = {"src/main/java/service/shell/Main.java"}
for f in java_files("src/main/java"):
    rel = os.path.relpath(f, d)
    code = strip_java_strings(open(f, encoding="utf-8", errors="replace").read())
    for rx, what in [(r"\b(FileWriter|FileOutputStream|RandomAccessFile|FileChannel|FileHandler)\b|\bFiles\s*\.\s*(write\w*|newOutputStream|newBufferedWriter|copy|move|delete\w*|createFile|createTemp\w*|createDirector\w*)\b", "a file write"),
                     (r"\bProcessBuilder\b|\bProcessHandle\b|\bRuntime\s*\.\s*getRuntime\s*\(\s*\)\s*\.\s*exec\b", "a process spawn"),
                     (r"\bSystem\s*\.\s*exit\s*\(", "System.exit"),
                     (r"\bnew\s+(?:\w+\.)*(PrintWriter|PrintStream|Formatter|Scanner)\s*\(", "a writer, print stream or scanner (any argument can name a file)")]:
        if re.search(rx, code):
            fail("main-purity", "%s uses %s: main code may not touch the files the verdict depends on, or end the process" % (rel, what))
    if re.search(r"\bRuntime\s*\.\s*getRuntime\s*\(\s*\)\s*\.\s*halt\b", code) and rel not in MAIN_HALT_OK:
        fail("main-purity", "%s calls Runtime.halt: only the pinned Main (the drain watchdog) may" % rel)
    if re.search(r"\bRuntime\s*\.\s*getRuntime\s*\(\s*\)\s*\.\s*(addShutdownHook|removeShutdownHook)\b", code) and rel not in MAIN_HALT_OK:
        fail("main-purity", "%s registers a shutdown hook: only the pinned Main may" % rel)
    # layer 4: the text-level mirror of the bytecode allowlist (TestPurity.mainAllowed). Every imported or qualified name in
    # main code must be inside the allowlist; a string literal that merely names a class is not code (strings are stripped).
    for _wild in re.finditer(r"^\s*import\s+(?:static\s+)?([\w.]+)\.\*\s*;", code, re.M):
        if not (_wild.group(1) == "service" or _wild.group(1).startswith("service.")):
            fail("main-purity", "%s has a wildcard import of %s: it hides which types main code uses" % (rel, _wild.group(1)))
    for _bare in re.finditer(r"\b(ModuleLayer|Module|StackWalker|ScopedValue|SecurityManager|ClassLoader|Compiler|ProcessHandle|ProcessBuilder)\b", code):
        fail("main-purity", "%s names java.lang.%s: a refused java.lang type (no module, class-loader, stack or process API in main code)" % (rel, _bare.group(1)))
    if rel not in MAIN_HALT_OK and re.search(r"\bRuntime\b", code):
        fail("main-purity", "%s names java.lang.Runtime: a refused java.lang type outside the pinned Main" % rel)
    _names = set(m.group(1) for m in re.finditer(r"^\s*import\s+(?:static\s+)?([\w.]+?)(?:\.\*)?\s*;", code, re.M))
    _names |= set(m.group(0) for m in re.finditer(r"(?<![\w.])(?:java|javax|jdk|sun|com|org|io|net)\.[A-Za-z_][\w.$]*", code))
    for _n in sorted(_names):
        if not main_name_ok(_n, rel in MAIN_HALT_OK):
            fail("main-purity", "%s uses %s, which is outside the main-code allowlist (java.lang minus Runtime/Process/ClassLoader/Module*, the named java.io and java.net types, java.util minus ServiceLoader/Scanner/Formatter/Properties/spi/zip/logging, java.time/math/util.concurrent/function/stream/regex, java.nio.charset, com.sun.net.httpserver and the declared third-party packages); jdk.*, javax.*, sun.*, java.lang.foreign/reflect/invoke/management, java.sql ... are refused by default" % (rel, _n))

RAN_END.add("main-purity")
# ---- static-analysis
RAN.add("static-analysis")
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

RAN_END.add("static-analysis")
# ---- forbidden-deps
RAN.add("forbidden-deps")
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

RAN_END.add("forbidden-deps")
# ---- zones
RAN.add("zones")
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
        src = strip_java(open(f, encoding="utf-8", errors="replace").read())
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

RAN_END.add("zones")
# ---- arch-test
RAN.add("arch-test")
at = strip_java(rd("src/test/java/service/architecture/ArchitectureTest.java") or "")
for tok, why in (('"service.core..', "a rule on service.core"), ('"service.shell..', "a rule naming service.shell"),
                 ('"service.orchestration..', "a rule on service.orchestration"), ("getenv", "the environment rule"),
                 ("@ArchTest", "@ArchTest rules"), ("AnalyzeClasses", "@AnalyzeClasses")):
    if tok not in (rd("src/test/java/service/architecture/ArchitectureTest.java") or ""):
        fail("arch-test", "ArchitectureTest lacks " + why)
if at and at.count("@ArchTest") < 4:
    fail("arch-test", "ArchitectureTest has fewer than 4 rules")

RAN_END.add("arch-test")
# ---- env-one-place
RAN.add("env-one-place")
for f in java_files("src/main/java"):
    rel = os.path.relpath(f, d)
    code = strip_java_strings(open(f, encoding="utf-8", errors="replace").read())
    if re.search(r"\bSystem\s*\.\s*(getenv|getProperty|getProperties)\b", code) and not rel.endswith("shell/Config.java"):
        fail("env-one-place", "%s reads the process environment/properties (only shell/Config.java may)" % rel)
cfg = strip_java_strings(rd("src/main/java/service/shell/Config.java") or "")
if not re.search(r"System\s*\.\s*getenv\(\)", cfg):
    fail("env-one-place", "Config.fromEnvironment must read System.getenv()")

RAN_END.add("env-one-place")
# ---- build-files: DISCOVER, then allowlist
RAN.add("build-files")
PINNED = {"build.gradle.kts", "settings.gradle.kts", "gradle.properties", "gradle.lockfile", "settings-gradle.lockfile", "buildscript-gradle.lockfile", "gradlew.bat",
          "gradle/libs.versions.toml", "gradle/verification-metadata.xml", "gradle/wrapper/gradle-wrapper.jar",
          "gradle/wrapper/gradle-wrapper.properties", "gradlew", "Makefile", "unit.mk", "Dockerfile", "image.lock",
          "src/test/resources/jqwik.properties", "production.yaml", ".editorconfig", ".dockerignore", ".gitignore"}
OPTIONAL = {".github/workflows/java-unit.yml"}
BUILDISH = re.compile(r"(\.gradle(\.kts)?|\.lockfile|\.toml|\.mk|\.properties|\.xml|\.lock|\.jar|\.ya?ml|\.json|\.cfg|\.conf|\.init)$|^(gradlew(\.bat)?|Makefile|Dockerfile[^/]*|\.editorconfig|\.dockerignore|\.gitignore|\.gitattributes|\.sdkmanrc|\.tool-versions|pom\.xml|checkstyle[^/]*|pmd[^/]*|spotbugs[^/]*)$|(^|/)init\.d/")
found = set()
for root, dirs, names in os.walk(d):
    dirs[:] = [x for x in dirs if x not in SKIPDIRS]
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
for root, dirs, _n in os.walk(d):
    dirs[:] = [x for x in dirs if x not in SKIPDIRS]
    for x in dirs:
        if x in ("buildSrc", "build-logic", "buildscripts", "includedBuild"):
            fail("build-files", "included-build directory " + os.path.relpath(os.path.join(root, x), d))
for gdir, _, gnames in os.walk(os.path.join(d, "gates")):
    for n in gnames:
        if n not in ("in-jdk.sh", "audit.sh", "unit-check.sh", "base-check.sh", "audit-components.py"):
            fail("build-files", "unpinned gate script: gates/" + n)

RAN_END.add("build-files")
# ---- build-argv
RAN.add("build-argv")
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
    # the ONE exemption: the cleanup trap, whose `|| true` guards a chmod so a failing cleanup can never replace the exit code
    # (gradle-shape pins the whole trap text; any other `|| true` in the file is a swallowed failure)
    if any(re.search(r"\|\|\s*(true\b|:(\s|$))", l.lower()) for l in t.splitlines() if "grep -E" not in l and not l.lstrip().startswith("#") and not l.startswith("trap 'cleanup_cid; [ -z \"$ghrun\" ] || { chmod -R u+w \"$ghrun\" 2>/dev/null || true; ")):
        fail("build-argv", rel + " swallows a failure")

RAN_END.add("build-argv")
# ---- suppressions
RAN.add("suppressions")
WEAK = re.compile(r"-XepDisable|-Xep:[A-Za-z]+:(OFF|WARN)|disable\(|excludedPaths|ignoreFailures|[iI]sEnabled\s*=\s*false|\benabled\s*=\s*false|-Xlint:none|-nowarn|allWarningsAsErrors\s*=\s*false")
for m in WEAK.finditer(build_code):
    fail("suppressions", "build option weakens the analysis: " + m.group(0))
PRAGMA = re.compile(r"spotless:(off|on)|@formatter|NOPMD|NOSONAR|CHECKSTYLE|noinspection|errorprone|NullAway|nullaway|SuppressWarnings|google-java-format", re.I)
for f in java_files("src"):
    raw = open(f, encoding="utf-8", errors="replace").read(); rel = os.path.relpath(f, d)
    for m in re.finditer(r"/\*.*?\*/|//[^\n]*", raw, re.S):
        if PRAGMA.search(m.group(0)):
            fail("suppressions", "tool pragma in a comment (%s): %s" % (rel, m.group(0)[:40]))
    code = strip_java(raw)
    for m in re.finditer(r"(?:java\.lang\.)?SuppressWarnings\s*\(([^)]*)\)", code):
        if not (rel.endswith("shell/HttpApi.java") and m.group(1).strip() == '"deprecation"'):
            fail("suppressions", "SuppressWarnings(%s) in %s is not the pinned use" % (m.group(1).strip(), rel))
    if re.search(r"(?<!\\)(?:\\\\)*\\u+[0-9a-fA-F]{4}", raw):
        fail("suppressions", "unicode escape in " + rel + " (it can spell anything)")
    if re.search(r"@interface\b", code):
        fail("suppressions", "annotation declaration in %s (a meta-annotation can hide a suppression)" % rel)
    if "/archfixtures/" not in rel and re.search(r"@(\w+\.)*(Disabled\w*|Enabled\w*|Tag|Timeout)\b|\bAssumptions\b|\bassume(True|False|That)\b", strip_java_strings(raw)):
        fail("suppressions", "a test is disabled, conditional or assumption-guarded in " + rel)
    if re.search(r"\b(NullUnmarked|SuppressFBWarnings|SuppressForbidden|Generated)\b", code):
        fail("suppressions", "suppression annotation in " + rel)
    if rel.startswith("src/main/java/service/core") or rel.startswith("src/main/java/service/orchestration"):
        if re.search(r"\b(Class\.forName|ClassLoader|java\.lang\.reflect|MethodHandles|ServiceLoader|System\.getenv|System\.getProperty)\b", code):
            fail("zones", "reflection, class loading by name or environment access in " + rel)

RAN_END.add("suppressions")
# ---- pinned-infrastructure
RAN.add("pinned-infrastructure")
import subprocess
# the slot token is spelled in two pieces: the assembler substitutes the literal token in every file, this one included
TOKEN = "<" + "SERVICE" + ">"
CONTEXTS = ['rootProject.name = "%s"', "build/install/%s/lib", "-t %s:dev"]
def unit_name():
    m = re.search(r'rootProject\.name\s*=\s*"([^"]+)"', rd("settings.gradle.kts") or "")
    return m.group(1) if m else None
def elide_dependencies(t):
    i = t.find("dependencies {")
    if i < 0:
        return t, None
    j, depth = t.index("{", i), 0
    for k in range(j, len(t)):
        depth += (t[k] == "{") - (t[k] == "}")
        if depth == 0:
            return t[:j + 1] + t[k:], t[j + 1:k]
    return t, None
PIN_FILES = ["Makefile", "unit.mk", "Dockerfile", "gates/in-jdk.sh", "gates/audit.sh", "gates/audit-components.py", "gates/base-check.sh", "settings.gradle.kts", "gradle.properties", "gradlew",
             "gradlew.bat", "gradle/wrapper/gradle-wrapper.properties", "gradle/wrapper/gradle-wrapper.jar", "image.lock",
             ".dockerignore", ".gitignore", ".editorconfig", "src/test/resources/jqwik.properties", "build.gradle.kts",
             "src/test/java/service/architecture/ArchitectureTest.java", "src/test/java/service/architecture/CorePurity.java",
             "src/test/java/service/architecture/PurityNegativeTest.java", "src/test/java/service/architecture/TestPurity.java",
             "src/test/java/service/architecture/TestPurityTest.java"]
WF = ".github/workflows/java-unit.yml"
def find_workflow():
    for c in (os.path.join(d, WF), os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(d))), WF)):
        if os.path.isfile(c):
            return c
    return None
def pin_of(rel, path=None):
    path = path or os.path.join(d, rel)
    if not isreg(path):
        return None
    try:
        b = open(path, "rb").read()
    except OSError:
        return None
    if rel.endswith(".jar"):
        return hashlib.sha256(b).hexdigest()
    t = b.decode("utf-8", "replace")
    name = unit_name()
    if name and name != TOKEN:
        for c in CONTEXTS:  # only the slot's own contexts: a name such as app also occurs elsewhere
            t = t.replace(c % name, c % TOKEN)
    if rel == "build.gradle.kts":
        t, _ = elide_dependencies(t)
    return hashlib.sha256(t.encode()).hexdigest()
# BEGIN PINS
PINS = {
    ".dockerignore": "2460c0754a763903ff0b988e5f6de889b1a78e2ac5d1510eb66c91c6766f1a70",
    ".editorconfig": "c412ef222542031cf9af05f0398eb2beb2342bff17e3ee519539b2574e29656e",
    ".github/workflows/java-unit.yml": "0f24d7ef7513341cf3685a192040fe2059840e1c828384bc8e307d993b3f5bc1",
    ".gitignore": "2460c0754a763903ff0b988e5f6de889b1a78e2ac5d1510eb66c91c6766f1a70",
    "Dockerfile": "3aacfb6112080b31f97ec2588a75804e53b1cd1ba5189a3562a4dde952293511",
    "Makefile": "5d5499788480389b04e98c208c19b4e1c7dfb0efd69f2608c0d20567117977c0",
    "build.gradle.kts": "2c1c40479cb4588dd647e1894a4bf0162b3344a8c7258104efb90b44942c621c",
    "gates/audit-components.py": "05594dde2757ea10ca7b2e5731279bd009a13a835bdd935a3eca8b1001269f38",
    "gates/audit.sh": "e368d1b1130550bb566f4277355dee0b71b1f38fff14085337ef6ff9f04fed4b",
    "gates/base-check.sh": "e1f0ac44b5804106140c253163e133384760f6464cd86675896908ed934bec79",
    "gates/in-jdk.sh": "74e066fd8481d0310fddfedacd6b483f674886d0a57e1b7d155b4f4392dcbb88",
    "gradle.properties": "6c7c07b274b09c085330e560f69da1880f0c271bba8ae4463aa16db2436c8e9b",
    "gradle/wrapper/gradle-wrapper.jar": "621008afc4f5d59357fcf06ffa644dd5aade5e091bdc363742710445f73cdaf8",
    "gradle/wrapper/gradle-wrapper.properties": "64018422157cc57489120c2d372a89f8a9920a8d1120c710314c4606e4aa3656",
    "gradlew": "e01b5c97892572c82405c02b96a3382379100e7d825ce7c48883d95c26928750",
    "gradlew.bat": "ad2fac6060c5b929bed15d428e09483e52747d0120874346861ad4ec324af64c",
    "image.lock": "1ad50c2724f5db4f5b08741bfbcf0a25ea265331353ebca62a89a8f9a4cf0dde",
    "settings.gradle.kts": "a7932bbaa4f2ed58cd2e82a77c0ed13bb2e6749c9029795e4e2be88c63109378",
    "src/test/java/service/architecture/ArchitectureTest.java": "3ed11a0e4a671515c82f47e3898011c697566fb955d3be5403635ce2d15d9ee2",
    "src/test/java/service/architecture/CorePurity.java": "9084b2ce0b776f606743d05cebbdc01e7bdb853a15eba2421b7694e7a1b275bd",
    "src/test/java/service/architecture/PurityNegativeTest.java": "1fed538cf0ba08e0841acd23a8525b6aff0356f235639bd5f0e21c1cfc47df7b",
    "src/test/java/service/architecture/TestPurity.java": "1debf3243c63b306d42c8e9d744678a7d04d3ecd775d7987b136f1087b119717",
    "src/test/java/service/architecture/TestPurityTest.java": "245c6c218cb134ef67c2e3d4ebc1d996bcf9c29f776be5031708666033485eef",
    "src/test/resources/jqwik.properties": "de0961a430a01e9c1a66133dc730aca79ae6d47c50b90300b2ad9989dd968a33",
    "unit.mk": "a07818bbd70536e4f6132af02501d3834bc8e09c437f631d9e5bd464e77723e1",
}
# END PINS
if repin:
    table = {rel: pin_of(rel) for rel in PIN_FILES}
    wf = find_workflow()
    table[WF] = pin_of(WF, wf) if wf else None
    if None in table.values():
        print("repin: a pinned file is missing: " + ",".join(k for k, v in table.items() if v is None)); sys.exit(2)
    block = "# BEGIN PINS\nPINS = {\n" + "".join('    "%s": "%s",\n' % (k, table[k]) for k in sorted(table)) + "}\n# END PINS"
    targets = [selfpath]
    if selfpath.endswith("scripts/service-java-check.sh"):
        targets.append(os.path.join(here, "template/gates/unit-check.sh"))
    for tp in targets:
        txt = open(tp).read()
        new_txt = re.sub(r"# BEGIN PINS\n.*?# END PINS", lambda m: block, txt, count=1, flags=re.S)
        open(tp, "w").write(new_txt)
    print("repin: %d pins written to %s" % (len(table), ", ".join(targets))); sys.exit(0)
for rel in PIN_FILES + [WF]:
    got = pin_of(rel, find_workflow() if rel == WF else None) if (rel != WF or find_workflow()) else None
    if got is None:
        fail("pinned-infrastructure", "pinned file is missing: " + rel); continue
    if PINS.get(rel) != got:
        fail("pinned-infrastructure", "%s differs from its pin: pinned infrastructure -- change the template and update the pin (--repin) in the same change (a service name that is a common word, e.g. app or gradle, collides with pinned text: rename the unit)" % rel)

RAN_END.add("pinned-infrastructure")
# ---- dependencies-block
RAN.add("dependencies-block")
_bt = rd("build.gradle.kts") or ""
_, _body = elide_dependencies(strip_java(_bt))
if _body is None:
    fail("dependencies-block", "no dependencies { } block in build.gradle.kts")
else:
    for ln in _body.splitlines():
        if ln.strip() and not re.fullmatch(r"\s*(implementation|testImplementation|testRuntimeOnly|errorprone)\(libs(\.[a-z][a-z0-9]*)+\)\s*", ln):
            fail("dependencies-block", "line outside the allowed grammar: " + ln.strip()[:70])

RAN_END.add("dependencies-block")
# ---- build-outputs
RAN.add("build-outputs")
BADDIRS = SKIPDIRS - {".git"}
try:
    g = subprocess.run(["git", "-C", d, "ls-files", "-z"], capture_output=True, timeout=20)
    tracked = [x for x in g.stdout.decode("utf-8", "replace").split("\0") if x] if g.returncode == 0 else None
except (OSError, subprocess.SubprocessError):
    tracked = None
for x in tracked or []:
    parts = x.split("/")
    if set(parts[:-1]) & BADDIRS or (x.endswith(".class")) or parts[-1] == ".jqwik-database" or (x.endswith(".jar") and x != "gradle/wrapper/gradle-wrapper.jar"):
        fail("build-outputs", "tracked build output: " + x)
for root, dirs, names in os.walk(os.path.join(d, "src")):
    for x in dirs:
        if x.lower() in ("generated", "gen", "generated-sources", "generated-src", "generated-test-sources"):
            fail("build-outputs", "generated-code directory: " + os.path.relpath(os.path.join(root, x), d))
for f in java_files("src"):
    raw = open(f, encoding="utf-8", errors="replace").read()
    if re.search(r"(?i)@(\w+\.)*Generated\b|generated by|do not edit|auto-?generated|@lombok", raw):
        fail("build-outputs", "generated-code marker in " + os.path.relpath(f, d))

RAN_END.add("build-outputs")
# ---- ascii
RAN.add("ascii")
for root, dirs, names in os.walk(d):
    dirs[:] = [x for x in dirs if x not in BADDIRS | {".git"}]
    for n in names:
        if n.endswith((".jar", ".class")) or n in ("gradlew", "gradlew.bat", ".jqwik-database"):
            continue
        fp = os.path.join(root, n)
        if not os.path.isfile(fp) or os.path.islink(fp):
            continue  # reported by `readable`; opening a fifo here would block
        try:
            b = open(fp, "rb").read()
        except OSError:
            continue
        bad = [c for c in b if c > 0x7E or (c < 0x20 and c not in (9, 10, 13))]
        if bad:
            fail("ascii", "non-ASCII or control byte 0x%02x in %s" % (bad[0], os.path.relpath(fp, d)))

RAN_END.add("ascii")
# ---- workflow-paths
RAN.add("workflow-paths")
wfp = find_workflow()
if wfp:
    wt = open(wfp, encoding="utf-8", errors="replace").read()
    if re.search(r"^\s*schedule:|\bcron:", wt, re.M):
        fail("workflow-paths", "the workflow defines a schedule (no scheduled workflows: the audit runs in `make verify` on every pull request and push)")
    lists = {}
    for trig in ("pull_request", "push"):
        m = re.search(r"^  %s:\n(?:    branches:[^\n]*\n)?    paths:\n((?:      - \"[^\"\n]+\"\n)+)" % trig, wt, re.M)
        lists[trig] = re.findall(r'"([^"]+)"', m.group(1)) if m else None
    if lists["pull_request"] is None or lists["pull_request"] != lists["push"]:
        fail("workflow-paths", "pull_request and push `paths` filters are missing or differ")
    else:
        def covers(p):
            return any(g == p or (g.endswith("/**") and p.startswith(g[:-2])) for g in lists["pull_request"])
        for p in sorted(PINNED | {"src/main/java/x", "src/test/java/x", "gates/x", "observability/x"}):
            if not covers(p):
                fail("workflow-paths", "a change to %s would not trigger the workflow" % p)
        if WF not in lists["pull_request"]:
            fail("workflow-paths", "the workflow does not list itself")

RAN_END.add("workflow-paths")
# ---- observability
RAN.add("observability")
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

RAN_END.add("observability")
# ---- alert-rules: this module SHIPS alert rules, so observability/ is a closed set of files and a rules file is REQUIRED (deleting
# observability/alerts/ is RED); its sibling test, the digest-pinned promtool image, the RUNBOOK headings (an alert's runbook annotation
# must point at its OWN heading), the per-alert severity and firing + quiet cases, the series each rule selects (declared in
# emitted-metrics.yaml AND in the README's required-metrics list) and the README alert table must all agree
RAN.add("alert-rules")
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
_ab = _alert_rules()
if _ab:
    fail("alert-rules", "; ".join(_ab))
RAN_END.add("alert-rules")
# ---- endpoints
RAN.add("endpoints")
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

RAN_END.add("endpoints")
# ---- production-yaml
RAN.add("production-yaml")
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

RAN_END.add("production-yaml")
# ---- secrets, gitignore
RAN.add("secrets")
for root, _, names in os.walk(d):
    if "/.gradle" in root or "/build" in root:
        continue
    for n in names:
        if n.endswith((".jar", ".class")):
            continue
        if not os.path.isfile(os.path.join(root, n)) or os.path.islink(os.path.join(root, n)):
            continue
        try:
            t = open(os.path.join(root, n), encoding="utf-8").read()
        except (OSError, UnicodeDecodeError):
            continue
        if re.search(r"-----BEGIN [A-Z ]*PRIVATE KEY-----", t) or re.search(r"AKIA[0-9A-Z]{16}", t):
            fail("secrets", "key material in " + os.path.relpath(os.path.join(root, n), d))
RAN_END.add("secrets")
RAN.add("gitignore")
gi = (rd(".gitignore") or "").split()
for need in ("build/", ".gradle/", ".gradle-home/"):
    if need not in gi:
        fail("gitignore", ".gitignore lacks " + need)

RAN_END.add("gitignore")
# ---- readable: a file the check cannot read, a symlink, a special file are failures, never empty files
RAN.add("readable")
def all_entries():
    for root, dirs, names in os.walk(d, followlinks=False):
        dirs[:] = [x for x in dirs if x not in SKIPDIRS]
        for n in sorted(dirs + names):
            if n == ".jqwik-database" and not os.path.islink(os.path.join(root, n)):
                continue  # jqwik's own untracked state; a TRACKED one fails `build-outputs` and `closed-world`
            yield os.path.join(root, n), os.path.relpath(os.path.join(root, n), d)
import stat as _st
for fp, rel in all_entries():
    st = os.lstat(fp)
    if _st.S_ISLNK(st.st_mode):
        fail("readable", "%s is a symlink: the build would follow it where the check does not look" % rel)
    elif not (_st.S_ISREG(st.st_mode) or _st.S_ISDIR(st.st_mode)):
        fail("readable", "%s is a special file (fifo, socket or device)" % rel)
    elif _st.S_ISREG(st.st_mode) and not rel.endswith((".jar", ".class")):
        try:
            with open(fp, "rb") as fh:
                fh.read().decode("utf-8")
        except (OSError, UnicodeDecodeError):
            fail("readable", "%s cannot be read as UTF-8: an unreadable file is a failure, not an empty file" % rel)

RAN_END.add("readable")
# ---- closed-world: every file is pinned, parsed, or in a named allowlisted class
RAN.add("closed-world")
ZONE_SRC = re.compile(r"^src/main/java/service/(core|orchestration|shell)/[\w/-]*[\w]\.java$")
TEST_SRC = re.compile(r"^src/test/java/service/[\w/]*\w+\.java$")
DOC = re.compile(r"^(README\.md|docs/[\w./-]+\.md)$")
REG = re.compile(r"^(observability/(spans|emitted-metrics)\.yaml|observability/(RUNBOOK\.md|image\.lock)|observability/alerts/[a-z-]+\.rules(\.test)?\.yml|registries/[\w.-]+\.ya?ml|security/known-bad-versions\.tsv)$")
GATE_FILES = {"gates/in-jdk.sh", "gates/audit.sh", "gates/unit-check.sh", "gates/base-check.sh", "gates/audit-components.py"}
CONVENTION = re.compile(r"(^|/)(build\.gradle(\.kts)?|settings\.gradle(\.kts)?|gradle\.properties|init\.gradle(\.kts)?|lombok\.config|[\w.-]+\.gradle(\.kts)?|[\w.-]+\.versions\.toml|verification-metadata\.xml|junit-platform\.properties|logback[\w.-]*\.xml|application[\w.-]*\.(properties|ya?ml))$|(^|/)(buildSrc|init\.d|mockito-extensions|META-INF)(/|$)|\.(jar|class)$")
tracked_all = None
try:
    _g = subprocess.run(["git", "-C", d, "ls-files", "-z"], capture_output=True, timeout=20)
    if _g.returncode == 0:
        tracked_all = [x for x in _g.stdout.decode("utf-8", "replace").split("\0") if x]
except (OSError, subprocess.SubprocessError) as _e:
    fail("closed-world", "git ls-files could not run (%s): tracked files cannot be judged, so the closed world is unverified" % type(_e).__name__)
files_here = set()
for fp, rel in all_entries():
    if not os.path.isdir(fp):
        files_here.add(rel)
for x in tracked_all or []:
    if set(x.split("/")[:-1]) & SKIPDIRS:
        fail("closed-world", "%s is tracked inside a directory the walk skips (%s): the skip list and the tracked-file ban are one list" % (x, ", ".join(sorted(SKIPDIRS))))
    files_here.add(x)
for rel in sorted(files_here):
    if rel in PINNED or rel in OPTIONAL or rel in GATE_FILES or ZONE_SRC.match(rel) or TEST_SRC.match(rel) or DOC.match(rel) or REG.match(rel):
        continue
    hint = " (a Gradle/JVM convention file the build reads: pin it in the check or remove it)" if CONVENTION.search(rel) else ""
    fail("closed-world", "%s is neither pinned, parsed nor in an allowlisted class (sources under the three zones, tests under src/test/java/service, README.md and docs/*.md, observability and registries yaml)%s" % (rel, hint))

RAN_END.add("closed-world")
# ---- ancestors: the build tool walks UP; refuse the convention names between the unit and the repository root
RAN.add("ancestors")
ANC_FILES = ["settings.gradle", "settings.gradle.kts", "gradle.properties", "init.gradle", "init.gradle.kts", "build.gradle", "build.gradle.kts", "lombok.config"]
def ancestors_of(p):
    cur = os.path.abspath(p)
    if os.path.isdir(os.path.join(cur, ".git")):
        return
    while True:
        par = os.path.dirname(cur)
        if par == cur:
            return
        cur = par
        yield cur
        if os.path.isdir(os.path.join(cur, ".git")) or os.path.isfile(os.path.join(cur, "repo.yaml")):
            return  # a .git FILE (worktree, submodule) does not stop the walk: only a repository directory does
for a in ancestors_of(d):
    for n in ANC_FILES:
        if os.path.lexists(os.path.join(a, n)):
            fail("ancestors", "%s sits above the unit: Gradle or the toolchain may read it (monorepo layout): remove it" % os.path.join(a, n))
    for n in (".gradle", "init.d"):
        if os.path.lexists(os.path.join(a, n)):
            fail("ancestors", "%s sits above the unit: remove it" % os.path.join(a, n))
guh = os.environ.get("GRADLE_USER_HOME")
if guh:
    for n in ("gradle.properties", "init.gradle", "init.gradle.kts", "init.d"):
        if os.path.lexists(os.path.join(guh, n)):
            fail("ancestors", "GRADLE_USER_HOME holds %s: it changes the build" % n)

RAN_END.add("ancestors")
# ---- test-sources: tests cannot exit green
RAN.add("test-sources")
TESTS = java_files("src/test/java")
cited = {}
for m in re.finditer(r":\s+([\w/]+\.java)::(\w+)\s*$", rd("production.yaml") or "", re.M):
    cited.setdefault(m.group(1), set()).add(m.group(2))
BAN = [(r"\bSystem\s*\.\s*exit\s*\(", "System.exit"), (r"\bRuntime\b", "Runtime (halt, exit, addShutdownHook)"), (r"\baddShutdownHook\b", "a shutdown hook"),
       (r"@\s*(\w+\.)*Disabled\w*\b", "@Disabled"), (r"\bAssumptions?\b", "Assumptions"), (r"\bassume\w+\s*\(", "an assume call"),
       (r"@\s*(\w+\.)*Enabled\w*\b", "an @Enabled* condition"), (r"@\s*(\w+\.)*Tag\s*\(", "@Tag (the build filters tags)"),
       (r"@\s*(\w+\.)*(DisabledIf\w*|EnabledIf\w*|EnabledOnOs|DisabledOnOs|EnabledOnJre|DisabledOnJre|EnabledForJreRange|DisabledForJreRange|EnabledInNativeImage|DisabledInNativeImage)\b", "a platform/environment condition"),
       (r"\bTest(Aborted|Skipped)Exception\b|\borg\.opentest4j\b", "an opentest4j abort/skip exception (a runtime skip)"),
       (r"\bClass\s*\.\s*forName\b|\bClassLoader\b|\bjava\.lang\.(reflect|invoke)\b|\bMethodHandles?\b|\bVarHandle\b|\.\s*getMethod\s*\(|\.\s*getDeclared\w+\s*\(", "reflection or method handles (an indirection to exit/halt)"),
       (r"\bProcessBuilder\b|\bProcessHandle\b|\.\s*halt\s*\(|\bsun\.|\bjdk\.internal\b", "a process, a halt or an internal API"),
       (r"\bfail\s*\(\s*\)\s*;\s*//", "x")]
BAN = BAN[:-1]
BAN += [(r"\.\s*main\s*\(|::\s*main\b", "a call of, or reference to, a method named main (Main.main installs a shutdown path that halts with 0)"),
        (r"\bjdk\.|\bcom\.sun\.|\bjavax\.(tools|management|script)\b|\bjava\.(lang\.(management|foreign|instrument)|util\.spi|rmi|sql)\b|\bModuleLayer\b|\bToolProvider\b|\bJShell\b|\bVirtualMachine\b",
         "a JDK tool, attach, management, foreign or module API (it can write the verdict files or end the JVM from outside the test model)")]
BAN += [(r"\borg\.junit\.jupiter\.api\.extension\b|@\s*(\w+\.)*(ExtendWith|RegisterExtension|TestFactory|TestTemplate|AddLifecycleHook)\b|\b(ExecutionCondition|TestExecutionListener|LauncherSessionListener)\b|\bnet\.jqwik\.api\.lifecycle\b",
         "the JUnit extension surface (extensions, conditions, factories, templates, lifecycle hooks) that can disable or rewrite a test at run time"),
        (r"\bServiceLoader\b", "ServiceLoader (it loads engines and extensions by name)"),
        (r"\bnew\s+(?:\w+\.)*(PrintWriter|Formatter|Scanner|OutputStreamWriter|InputStreamReader)\s*\(|\bnew\s+(?:\w+\.)*PrintStream\s*\((?!\s*(new\s+ByteArrayOutputStream\b|buf\b))",
         "a writer or scanner built on a file or path"),
        (r"\bimport\s+static\s+java\.nio\.file\.Files\b|\bimport\s+java\.nio\.file\.\*", "a wildcard or static import of java.nio.file / Files (it hides the file calls)"),
        (r"\b(FileWriter|FileOutputStream|FileInputStream|FileReader|RandomAccessFile|FileChannel|FileHandler)\b|\bFiles\s*\.\s*(write\w*|newOutputStream|newBufferedWriter|copy|move|delete\w*|createFile|createTemp\w*|createDirector\w*|setLastModifiedTime|setPosixFilePermissions)\b",
         "a file write (the verdict's inputs live on a disk a test could reach)")]
for f in TESTS:
    rel = os.path.relpath(f, d)
    code = strip_java_strings(open(f, encoding="utf-8", errors="replace").read())
    if "/archfixtures/" in rel:
        if re.search(r"@(?:\w+\.)*(Test|ParameterizedTest|Property|ArchTest|TestFactory|RepeatedTest)\b", code):
            fail("test-sources", "%s is a planted-violation fixture and must hold no test" % rel)
        continue
    for rx, what in BAN:
        if re.search(rx, code):
            fail("test-sources", "%s uses %s: a test that skips or exits can end green without proving anything" % (rel, what))
    if re.search(r"\babstract\s+class\b", code) and re.search(r"@(?:\w+\.)*(Test|ParameterizedTest|Property|ArchTest)\b", code):
        fail("test-sources", "%s is an abstract class holding tests: its tests run only through subclasses the check cannot see" % rel)
_ex, _nested = expected_tests()
for rel, mname in _nested:
    fail("test-sources", "%s: test method %s is not in the top-level class: the runner will not discover it" % (rel, mname))
for f, methods in sorted(cited.items()):
    t = rd("src/test/java/service/" + f)
    if t is None:
        continue
    code = strip_java_strings(t)
    if re.search(r"\babstract\s+class\b", code):
        fail("test-sources", "cited test file %s declares an abstract class" % f)
    for mname in sorted(methods):
        mm = re.search(r"((?:@[\w.]+(?:\([^)]*\))?\s*)+)(?:public\s+|protected\s+|private\s+|static\s+|final\s+)*[\w<>\[\], ?.]+\s+%s\s*[(=]" % re.escape(mname), code)
        ann = mm.group(1) if mm else ""
        if not re.search(r"@(?:\w+\.)*(Test|ArchTest|Property)\b", ann) and not (re.search(r"@ParameterizedTest\b", ann) and re.search(r"@(\w*Source)\b", ann)):
            fail("test-sources", "cited test %s::%s is not a real @Test, @ParameterizedTest with a source, @Property or @ArchTest method" % (f, mname))
bt = strip_java(rd("build.gradle.kts") or "")
if len(re.findall(r"failOnNoDiscoveredTests\s*=\s*true", bt)) < 2:
    fail("test-sources", "both test tasks must set failOnNoDiscoveredTests = true: a run that discovers nothing is not green")
if re.search(r"includeTags|excludeTags|ignoreFailures|failOnNoDiscoveredTests\s*=\s*false", bt):
    fail("test-sources", "the build filters tags or ignores failures")

RAN_END.add("test-sources")
# ---- core-purity: the text-level allowlist (the bytecode allowlist is ArchUnit's CorePurity)
RAN.add("core-purity")
JL_ALL = set("AutoCloseable Boolean Byte Character Class ClassLoader ClassValue Double Enum Float InheritableThreadLocal Integer Long Math Module ModuleLayer Number Object Package Process ProcessBuilder ProcessHandle Record Runtime RuntimePermission ScopedValue SecurityManager Short StackTraceElement StackWalker StrictMath String StringBuffer StringBuilder System Thread ThreadGroup ThreadLocal Throwable Void Appendable CharSequence Cloneable Comparable Iterable Readable Runnable InterruptedException ReflectiveOperationException ClassNotFoundException Error".split())
def java_set(name):
    t = rd("src/test/java/service/architecture/CorePurity.java") or ""
    m = re.search(r"%s\s*=\s*Set\.of\((.*?)\);" % name, t, re.S)
    return set(re.findall(r'"([^"]+)"', m.group(1))) if m else None
ALLOW = {"java.lang": java_set("JAVA_LANG"), "java.util": java_set("JAVA_UTIL"), "java.time": java_set("JAVA_TIME")}
for k, v in ALLOW.items():
    if not v:
        fail("core-purity", "src/test/java/service/architecture/CorePurity.java declares no allowlist for " + k)
        ALLOW[k] = set()
    elif k == "java.lang" and v & {"System", "Runtime", "Thread", "ProcessBuilder", "Process", "ClassLoader", "Module", "StackWalker"}:
        fail("core-purity", "the java.lang allowlist names System, Runtime, Thread, a process, a loader or a reflective type")
    elif k == "java.util" and v & {"Random", "Timer", "ServiceLoader", "UUID", "Scanner", "Locale", "ResourceBundle", "Date", "Calendar"}:
        fail("core-purity", "the java.util allowlist names a source of time, randomness, I/O or ambient state")
    elif k == "java.time" and v & {"Clock", "ZoneId", "ZonedDateTime", "OffsetDateTime"}:
        fail("core-purity", "the java.time allowlist names a clock or a zone")
def type_ok(fqn):
    segs = fqn.split(".")
    pk = []
    for s in segs:
        if s[:1].isupper():
            break
        pk.append(s)
    pkg = ".".join(pk)
    cls = segs[len(pk)] if len(pk) < len(segs) else ""
    if pkg == "service.core" or pkg.startswith("service.core.") or pkg == "org.jspecify.annotations":
        return True
    if pkg == "java.math":
        return True
    return pkg in ALLOW and cls in ALLOW[pkg]
MUT = r"(HashSet|ArrayList|HashMap|TreeMap|TreeSet|LinkedHashMap|LinkedHashSet|ArrayDeque|StringBuilder|StringBuffer|\[\])"
for f in java_files("src/main/java/service/core"):
    rel = os.path.relpath(f, d)
    code = strip_java_strings(open(f, encoding="utf-8", errors="replace").read())
    body_lines = []
    for ln in code.splitlines():
        m = re.match(r"\s*import\s+(static\s+)?([\w.]+?)(\.\*)?\s*;", ln)
        if m:
            if m.group(3) and not m.group(2).startswith("service.core"):
                fail("core-purity", "%s: wildcard import of %s hides what the zone depends on" % (rel, m.group(2)))
            elif not type_ok(m.group(2)):
                fail("core-purity", "%s imports %s, which is not on the purity allowlist" % (rel, m.group(2)))
        else:
            body_lines.append(ln)
    body = "\n".join(body_lines)
    for m in re.finditer(r"\b(?:java|javax|jdk|sun|com|org|io|net)\.[a-z]\w*(?:\.[a-z]\w*)*\.[A-Z]\w*", body):
        if not type_ok(m.group(0)):
            fail("core-purity", "%s names %s inline, which is not on the purity allowlist" % (rel, m.group(0)))
    for ident in sorted(set(re.findall(r"\b[A-Z]\w*\b", body)) & JL_ALL):
        if ident not in ALLOW["java.lang"]:
            fail("core-purity", "%s uses java.lang %s, which is not on the purity allowlist" % (rel, ident))
    for rx, what in [(r"\.\s*now\s*\(", "a clock read (now)"), (r"\bMethodHandles?\b|\bVarHandle\b", "method handles"), (r"\bServiceLoader\b", "ServiceLoader"),
                     (r"\.reflect\b|\bforName\s*\(|\bgetDeclared\w*\s*\(", "reflection"), (r"\bnew\s+Random\b|\bThreadLocalRandom\b|\bUUID\b", "randomness")]:
        if re.search(rx, body):
            fail("core-purity", "%s uses %s" % (rel, what))
    for m in re.finditer(r"\bstatic\b([^;{}]*);", body):
        decl = m.group(1)
        head = decl.split("=")[0]
        if "(" in head or re.search(r"\b(class|record|interface|enum)\b", head):
            continue
        if not re.search(r"\bfinal\b", head):
            fail("core-purity", "%s declares static mutable state (non-final static field)" % rel)
        elif re.search(r"\b%s" % MUT, decl):
            fail("core-purity", "%s declares a static final mutable collection or array" % rel)
for need in ("clock", "random", "system", "process", "thread", "concurrent", "reflect", "invoke", "serviceloader", "io", "nio", "staticmutable", "entropy", "recordarray", "collectionstate"):
    if not os.path.isfile(os.path.join(d, "src/test/java/service/archfixtures/%s/Bad.java" % need)):
        fail("core-purity", "no planted violation fixture for the %s family" % need)
for need in ("exit", "halt", "forname", "reflect", "invoke", "abort", "assume", "filewrite", "process", "channel", "fileread", "sysprop", "getenv", "stdout", "threadhook", "management", "ioclass", "getresource", "processhandle", "writestring", "printwriter", "formatter", "logging", "urlfile", "newoutputstream", "serviceloader", "methodref", "testfactory", "extension", "obsread", "httpfile", "tofile"):
    if not os.path.isfile(os.path.join(d, "src/test/java/service/archfixtures/tests/%s/Bad.java" % need)):
        fail("core-purity", "no planted violation fixture for the test-code family %s" % need)
    if '"%s"' % need not in (rd("src/test/java/service/architecture/TestPurityTest.java") or ""):
        fail("core-purity", "TestPurityTest does not assert the test-code family %s is caught" % need)
neg = rd("src/test/java/service/architecture/PurityNegativeTest.java") or ""
for need in ("clock", "random", "system", "process", "thread", "concurrent", "reflect", "invoke", "serviceloader", "io", "nio", "staticmutable", "entropy", "recordarray", "collectionstate"):
    if '"%s"' % need not in neg:
        fail("core-purity", "PurityNegativeTest does not assert the %s family is caught" % need)

RAN_END.add("core-purity")
# ---- repositories: the pinned list, no substitution, no included builds, no init scripts
RAN.add("repositories")
settings_c = strip_java(rd("settings.gradle.kts") or "")
def blocks(text, kw):
    out = []
    for m in re.finditer(r"\b%s\s*\{" % kw, text):
        depth, j = 0, m.end() - 1
        for k in range(j, len(text)):
            depth += (text[k] == "{") - (text[k] == "}")
            if depth == 0:
                out.append(text[j + 1:k]); break
    return out
if re.sub(r"(mavenCentral|gradlePluginPortal)\(\)", "", " ".join(blocks(settings_c + strip_java(rd("build.gradle.kts") or ""), "repositories"))).strip():
    fail("repositories", "a repositories block lists something other than mavenCentral() and gradlePluginPortal()")
for rel in ["settings.gradle.kts", "build.gradle.kts", "gradle.properties", "Makefile", "unit.mk", "Dockerfile"]:
    t = strip_java(rd(rel) or "") if rel.endswith(".kts") else (rd(rel) or "")
    for rx, what in [(r"mavenLocal|flatDir|jcenter|\bivy\s*[({]", "mavenLocal/flatDir/jcenter/ivy"), (r"https?://(?!(repo\.maven\.apache\.org|plugins\.gradle\.org|services\.gradle\.org))[^\s\"']*maven", "a non-pinned repository URL"),
                     (r"(?<![\w-])http://", "an http:// URL"), (r"dependencySubstitution|substitute\s*\(|resolutionStrategy|includeBuild|useTarget|replacedBy|dependencyResolutionManagement\s*\{[^}]*rulesMode", "dependency substitution, resolutionStrategy or includeBuild"),
                     (r"--init-script|(?<![\w-])-I\s|init\.gradle", "an init script")]:
        if rel != "build.gradle.kts" or what != "dependency substitution, resolutionStrategy or includeBuild":
            if re.search(rx, t):
                fail("repositories", "%s uses %s" % (rel, what))

# ORIGINS: the groups a locked or declared artifact may come from. The pin table is rewritten by --repin; this table is
# NOT: it is code, so a change to it is a change beyond the pin table and the base-ref check refuses it (a reviewer
# approves it by merging past that check). Reachability by group, not by edge: the exact graph needs resolution, which is the
# Gradle part (`./gradlew dependencies`), not this check.
ORIGINS = {
    "antlr", "aopalliance", "com.diffplug.durian", "com.diffplug.spotless", "com.ethlo.time", "com.fasterxml.jackson", "com.fasterxml.jackson.core",
    "com.fasterxml.jackson.dataformat", "com.fasterxml.woodstox", "com.github.ben-manes.caffeine", "com.github.kevinstern", "com.github.package-url",
    "com.google.auto", "com.google.auto.service", "com.google.auto.value", "com.google.code.gson", "com.google.errorprone",
    "com.google.googlejavaformat", "com.google.guava", "com.google.inject", "com.google.j2objc", "com.google.protobuf",
    "com.googlecode.concurrent-trees", "com.googlecode.javaewah", "com.networknt", "com.squareup.okhttp3", "com.squareup.okio",
    "com.tngtech.archunit", "com.uber.nullaway", "commons-codec", "dev.equo.ide", "info.solidsoft.gradle.pitest", "info.solidsoft.pitest",
    "io.github.eisop", "io.github.java-diff-utils", "io.micrometer", "io.opentelemetry", "io.prometheus", "javax.inject", "net.jqwik",
    "net.ltgt.errorprone", "net.ltgt.gradle", "net.sf.jopt-simple", "org.antlr", "org.apache.commons", "org.apache.httpcomponents",
    "org.apache.maven", "org.apache.maven.resolver", "org.apiguardian", "org.checkerframework", "org.codehaus.plexus", "org.codehaus.woodstox",
    "org.commonmark", "org.cyclonedx", "org.cyclonedx.bom", "org.eclipse.jgit", "org.eclipse.platform", "org.eclipse.sisu", "org.hdrhistogram",
    "org.jetbrains", "org.jetbrains.kotlin", "org.jspecify", "org.junit", "org.junit.jupiter", "org.junit.platform", "org.opentest4j", "org.ow2.asm",
    "org.pcollections", "org.pitest", "org.safere", "org.slf4j", "org.tukaani", "org.yaml",
}
RAN_END.add("repositories")
# ---- lock-reach: no orphan lock lines, versions match the declared ones, a checksum per locked version
RAN.add("lock-reach")
try:
    cat = tomllib.loads(rd("gradle/libs.versions.toml") or "")
except tomllib.TOMLDecodeError:
    cat = {}
cvers = cat.get("versions", {})
decl = {}
for k, v in cat.get("libraries", {}).items():
    mod = v.get("module") or "%s:%s" % (v.get("group"), v.get("name"))
    ver = v.get("version")
    decl[mod] = cvers.get(ver.get("ref")) if isinstance(ver, dict) else ver
for k, v in cat.get("plugins", {}).items():
    ver = v.get("version")
    decl["%s:%s.gradle.plugin" % (v.get("id"), v.get("id"))] = cvers.get(ver.get("ref")) if isinstance(ver, dict) else ver
dgroups = {m.split(":")[0] for m in decl}
for _g in sorted(dgroups - ORIGINS):
    fail("lock-reach", "the catalog declares group %s, which is not in ORIGINS" % _g)
FORCED = dict(re.findall(r'"([\w.-]+:[\w.-]+):([\w.-]+)"', rd("build.gradle.kts") or ""))
verified = {}
try:
    vroot = ET.fromstring(rd("gradle/verification-metadata.xml") or "<x/>")
    for c in vroot.iter():
        if c.tag.split("}")[-1] == "component":
            verified[(c.get("group"), c.get("name"), c.get("version"))] = any(
                s.tag.split("}")[-1] == "sha256" and re.fullmatch(r"[0-9a-f]{64}", s.get("value", "") or "") for a in c for s in a)
except ET.ParseError:
    pass
# security/known-bad-versions.tsv: a small, dated, in-repo FLOOR (not an audit): exact versions known to carry an advisory. No network.
KNOWN_BAD = {}
_kb = rd("security/known-bad-versions.tsv")
if _kb is None:
    fail("lock-reach", "security/known-bad-versions.tsv is missing or not a regular file")
else:
    for _n, _ln in enumerate(_kb.splitlines(), 1):
        if not _ln.strip() or _ln.startswith("#") or _ln.startswith("package\t"):
            continue
        _c = _ln.split("\t")
        if (len(_c) != 5 or not re.fullmatch(r"[\w.-]+:[\w.-]+", _c[0]) or not re.fullmatch(r"[0-9][\w.-]*(,[0-9][\w.-]*)*", _c[1])
                or not re.fullmatch(r"(GHSA(-[0-9a-z]{4}){3}|CVE-[0-9]{4}-[0-9]{4,})", _c[2]) or not re.fullmatch(r"20[0-9]{2}-[01][0-9]-[0-3][0-9]", _c[3]) or not _c[4].strip()):
            fail("lock-reach", "known-bad-versions.tsv:%d is not `group:artifact<TAB>exact,versions<TAB>advisory<TAB>YYYY-MM-DD<TAB>source`: %r" % (_n, _ln[:60]))
            continue
        for _v in _c[1].split(","):
            KNOWN_BAD[(_c[0], _v)] = (_c[2], _c[3])
    if not KNOWN_BAD:
        fail("lock-reach", "known-bad-versions.tsv lists no version: an empty list proves nothing")
# a known-bad artifact must not be TRUSTED either: a component the metadata still carries (Gradle keeps old entries on an incremental rewrite) is refused
for (_g, _a, _v) in sorted(verified, key=str):
    if ("%s:%s" % (_g, _a), _v) in KNOWN_BAD:
        fail("lock-reach", "known-bad: verification-metadata.xml still trusts %s:%s:%s, which is on security/known-bad-versions.tsv (%s, added %s): rewrite the metadata from scratch with make lock-write" % ((_g, _a, _v) + KNOWN_BAD[("%s:%s" % (_g, _a), _v)]))
for lf in ("gradle.lockfile", "settings-gradle.lockfile", "buildscript-gradle.lockfile"):
    for ln in (rd(lf) or "").splitlines():
        m = re.match(r"([\w.-]+):([\w.-]+):([^=\s]+)=", ln)
        if not m:
            continue
        g, a, v = m.groups()
        if ("%s:%s" % (g, a), v) in KNOWN_BAD:
            fail("lock-reach", "known-bad: %s: %s:%s:%s is on security/known-bad-versions.tsv (%s, added %s): move it to a fixed version" % ((lf, g, a, v) + KNOWN_BAD[("%s:%s" % (g, a), v)]))
        if g not in ORIGINS:
            fail("lock-reach", "%s: %s:%s comes from a group that is not in ORIGINS (a new origin is reviewed code, not a lock change)" % (lf, g, a))
        want = decl.get("%s:%s" % (g, a))
        if want is not None and want != v and FORCED.get("%s:%s" % (g, a)) != v:
            fail("lock-reach", "%s: %s:%s is locked at %s but declared at %s" % (lf, g, a, v, want))
        if not verified.get((g, a, v)):
            fail("lock-reach", "%s: %s:%s:%s has no sha256 in verification-metadata.xml" % (lf, g, a, v))

# the audit covers the tool classpaths too: the audit recipe generates a component list from the checksum file and scans it in
# the same run as the locks, and the generator must list EVERY JAR component of the metadata (a generator that skips JARs
# would leave the audit green over code it never saw)
_au = []
_inrec = False
for _ln in (rd("unit.mk") or "").splitlines():
    if re.match(r"^audit:(?!=)", _ln):
        _inrec = True
    elif _inrec and _ln.startswith("\t"):
        _au.append(re.split(r"\s#", _ln.strip(), maxsplit=1)[0].strip())
    elif _inrec:
        break
_au = [_l for _l in _au if _l and not _l.startswith("#") and not _l.startswith("@#")]
if not _au:
    fail("lock-reach", "audit: unit.mk has no audit recipe")
else:
    _gen = [_i for _i, _l in enumerate(_au) if re.match(r"@?python3 -E -s \S*gates/audit-components\.py \S*gradle/verification-metadata\.xml \S*build/audit/gradle\.lockfile$", _l)]
    _scan = [_i for _i, _l in enumerate(_au) if re.match(r"@?\S*gates/audit\.sh ", _l)]
    if not _gen:
        fail("lock-reach", "audit: the recipe does not generate the component list from gradle/verification-metadata.xml (python3 -E -s gates/audit-components.py <metadata> build/audit/gradle.lockfile): tool classpaths would go unaudited")
    if not _scan:
        fail("lock-reach", "audit: the recipe runs no `gates/audit.sh --lockfile=...` line (the scanner runs only through that script: it removes its container by id)")
    else:
        for _lf in ("/src/gradle.lockfile", "/src/buildscript-gradle.lockfile", "/src/build/audit/gradle.lockfile"):
            if "--lockfile=" + _lf not in _au[_scan[0]].split():
                fail("lock-reach", "audit: the scanner line does not read --lockfile=%s" % _lf)
        if _gen and _gen[0] > _scan[0]:
            fail("lock-reach", "audit: the component list is generated AFTER the scanner ran")
# the generator is NEVER executed here: this check is the trust anchor and must not run a file of the tree it judges. The file is pinned
# (pinned-infrastructure) and its behaviour is proven by the module selftest, which runs it on planted metadata.
if not isreg(os.path.join(d, "gates/audit-components.py")):
    fail("lock-reach", "gates/audit-components.py is missing or not a regular file")
RAN_END.add("lock-reach")
# ---- base-ref: the workflow runs the BASE ref's check; the README says what is code and what is settings
RAN.add("base-ref")
_wf = open(find_workflow(), encoding="utf-8", errors="replace").read() if find_workflow() else None
if _wf is not None and not (re.search(r"if:\s*github\.event_name == 'pull_request'", _wf) and "base-check.sh" in _wf and re.search(r"git show \"\$base:", _wf) and "fetch-depth: 0" in _wf):
    fail("base-ref", "the workflow does not run the base ref's gates/base-check.sh on pull_request (fetch-depth 0, git show of the base copy)")
bc = rd("gates/base-check.sh") or ""
if not re.search(r"git show \"\$ref:", bc) or "--split" not in bc or "::warning::pin" not in bc:
    fail("base-ref", "gates/base-check.sh must take the check from the base ref and annotate moved pins")
rm_t = rd("README.md") or ""
if "## What protects the gates" not in rm_t or "CODEOWNERS" not in rm_t:
    fail("base-ref", "README.md lacks the section `What protects the gates` naming CODEOWNERS")

RAN_END.add("base-ref")
# ---- service-name: any legal name must produce a green unit
RAN.add("service-name")
_nm = unit_name()
if _nm is None or not re.fullmatch(r"[a-z][a-z0-9-]{0,39}", _nm) and _nm != TOKEN:
    fail("service-name", "rootProject.name %r is not lowercase kebab-case (<= 40): the pins normalise exactly the slot contexts and the assembler's slot charset is lower-digits-dash" % _nm)

RAN_END.add("service-name")
# ---- packages: package == path in EVERY source set, no type declared twice across source sets (shadowing)
RAN.add("packages")
_decl = {}
for sset in ("src/main/java", "src/test/java"):
    for f in java_files(sset):
        rel = os.path.relpath(f, d)
        code = strip_java_strings(open(f, encoding="utf-8", errors="replace").read())
        pk = re.findall(r"^\s*package\s+([\w.]+)\s*;", code, re.M)
        want = os.path.dirname(os.path.relpath(f, os.path.join(d, sset))).replace("/", ".")
        if len(pk) != 1 or pk[0] != want:
            fail("packages", "%s declares package %s; the path implies %s (exactly one, equal to the path)" % (rel, pk, want))
        depth = 0
        for m in re.finditer(r"[{}]|\b(?:class|interface|enum|record)\s+(\w+)", code):
            if m.group(0) == "{":
                depth += 1
            elif m.group(0) == "}":
                depth -= 1
            elif depth == 0:
                _decl.setdefault("%s.%s" % (want, m.group(1)), []).append(rel)
for fq, where in sorted(_decl.items()):
    if len(where) > 1:
        fail("packages", "%s is declared in %s: a class in another source set shadows it" % (fq, " and ".join(where)))

RAN_END.add("packages")
# ---- manifest (module tree only)
RAN.add("manifest")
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

RAN_END.add("manifest")
# ---- self-count: every rule section ran under the filter the caller gave (a section that reassigns `only` skips all later ones)
_MODES = {"canary", "base-split", "test-reports", "self-count"}
if not only0:
    _missing = sorted(set(RULES) - _MODES - RAN)
    if _missing:
        only = only0
        fail("self-count", "%d of %d rules ran: never executed: %s" % (len(RULES) - len(_MODES) - len(_missing), len(RULES) - len(_MODES), ", ".join(_missing)))
    _unfinished = sorted((set(RULES) - _MODES - set(_missing)) - RAN_END)
    if _unfinished:
        only = only0
        fail("self-count", "%d rules started but never reached the end of their section (an early exit, a skipped branch or a swallowed error): %s" % (len(_unfinished), ", ".join(_unfinished)))
if only != only0:
    only = only0
    fail("self-count", "a rule section reassigned the --only filter: every later rule was silently skipped")
if fails:
    print("\n".join(fails))
print("service-java-check: ok" if not fails else "service-java-check: FAIL %d" % len(fails))
sys.exit(0 if not fails else 1)
PY
