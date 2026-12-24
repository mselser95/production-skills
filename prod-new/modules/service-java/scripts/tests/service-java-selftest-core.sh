#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016,SC2030,SC2031
# service-java-selftest-core.sh (run as service-java-{a,b,c}-selftest.sh): drives service-java-check.sh against the real template (green control) and
# against one mutation per rule. Every case asserts that the mutation APPLIED (a vacuous edit is a failure)
# and that the check goes RED with that rule's name AND the failure message. Hermetic, seconds.
#   SELFTEST_CHECK=PATH      run another copy of the check (the neuter script uses it)
#   SELFTEST_ONLY=RULE[,RULE...]  run only the cases of those rules (plus the control); `unscoped` = the cases that belong to no rule
#   SELFTEST_ANNOUNCE_ONLY=1 print the `manifest cases:` line and stop
set -uo pipefail
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detach
shopt -u patsub_replacement 2>/dev/null || true   # bash 5.2: `&` in a ${x/pat/rep} replacement is literal, as in 3.2
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOD="$(cd "$HERE/../.." && pwd)"
CHECK="${SELFTEST_CHECK:-$MOD/scripts/service-java-check.sh}"
if [ -f "$MOD/module.json" ]; then MANI=1; echo "manifest cases: run"; else MANI=0; echo "manifest cases: skipped (no module.json: assembled repository)"; fi
[ -z "${SELFTEST_ANNOUNCE_ONLY:-}" ] || exit 0
TPL="$MOD/template"; [ -d "$TPL" ] || TPL="$MOD"
# ---- PARTS. The repo runs this engine as service-java-{a,b,c}-selftest.sh (the whole took 119 s on a CI shard and was the selftest
# floor); each wrapper sets SELFTEST_PART and runs this file. A part runs the rules the table below gives it: every rule owned
# by EXACTLY ONE part. A rule the source runs (a `mut`/`mutfn` first word, or a section selector) that no row owns, a row whose
# rule no case uses, and a rule owned twice are each a FAIL in EVERY part, so a rule cannot fall out of the union unnoticed.
# A rule too heavy for one part is cut in two OWNED UNITS: `mut RULE.2 ...` (the check still reports `FAIL RULE:`; the unit is only the ownership grain; p156).
# SELFTEST_ONLY (set) wins over SELFTEST_PART; neither set = every rule (the module's single suite). `unscoped` = the cases of no rule.
# SELFTEST_OWNERSHIP_ONLY=1 prints the ownership verdict and stops (the suite runs it on mutated copies of this file).
#own gradle-shape a
#own gradle-shape.2 c
#own gradle-wrappers b
#own gradle-wrappers.2 a
#own lock-reach b
#own alert-rules b
#own ancestors c
#own arch-test c
#own ascii c
#own base-ref c
#own base-split c
#own build-argv c
#own build-files c
#own build-no-version c
#own build-outputs c
#own canary c
#own closed-world c
#own core-purity c
#own dependencies-block c
#own dockerfile c
#own endpoints c
#own env-one-place c
#own exact-pins c
#own files c
#own forbidden-deps c
#own gitignore c
#own host-guard c
#own image-digest c
#own locking c
#own main-purity c
#own manifest c
#own observability c
#own packages c
#own pinned-infrastructure c
#own production-yaml c
#own readable c
#own repositories c
#own secrets c
#own self-count c
#own service-name c
#own shipped c
#own static-analysis c
#own suppressions c
#own targets c
#own test-reports c
#own test-sources b
#own test-sources.2 c
#own toolchain c
#own unscoped c
#own verification c
#own workflow-paths c
#own wrapper-pin c
#own zones c
# sj_ownership FILE: prints one line per violation; returns 0 when the table and the rules FILE runs agree, one owner each
sj_ownership() { local src="$1" used owned dup miss extra
  used="$({ grep -oE '^[[:space:]]*(mut|mutfn) +[a-z0-9.-]+' "$src" | awk '{print $2}'; grep -oE '(^|[^a-z_])sel +[a-z0-9.-]+' "$src" | awk '{print $NF}'; } | sort -u)"
  owned="$(grep -E '^#own [a-z0-9.-]+ [abc]$' "$src" | awk '{print $2}' | sort)"
  dup="$(uniq -d <<<"$owned")"; miss="$(comm -23 <(printf '%s\n' "$used") <(uniq <<<"$owned"))"; extra="$(comm -13 <(printf '%s\n' "$used") <(uniq <<<"$owned"))"
  [ -z "$used" ] && echo "no rule found in $src (the extraction is broken)"
  [ -z "$dup" ] || echo "owned twice: $(tr '\n' ' ' <<<"$dup")"
  [ -z "$miss" ] || echo "owned by no part: $(tr '\n' ' ' <<<"$miss")"
  [ -z "$extra" ] || echo "owned but run by no case: $(tr '\n' ' ' <<<"$extra")"
  [ -n "$used" ] && [ -z "$dup$miss$extra" ]; }
if [ -n "${SELFTEST_OWNERSHIP_ONLY:-}" ]; then
  if sj_out="$(sj_ownership "$HERE/service-java-selftest-core.sh")"; then echo "ownership: ok"; exit 0; else echo "FAIL ownership: $sj_out"; exit 1; fi
fi
if [ -z "${SELFTEST_ONLY:-}" ] && [ -n "${SELFTEST_PART:-}" ]; then
  case "$SELFTEST_PART" in a|b|c) :;; *) echo "service-java-selftest: SELFTEST_PART must be a, b or c" >&2; exit 2;; esac
  SELFTEST_ONLY="$(grep -E "^#own [a-z0-9.-]+ $SELFTEST_PART\$" "$HERE/service-java-selftest-core.sh" | awk '{print $2}' | paste -sd, -)"
  [ -n "$SELFTEST_ONLY" ] || { echo "service-java-selftest: part $SELFTEST_PART owns no rule" >&2; exit 2; }
fi
# Cases are hermetic and tiny: never run on the host (a runaway must die with a container).
if [ ! -e /.dockerenv ] && [ -z "${SELFTEST_ALLOW_HOST:-}" ] && [ "${GITHUB_ACTIONS:-}" != true ]; then echo "service-java-selftest: run it inside ps-ci:26.04 with -e TMPDIR=/tmp (SELFTEST_ALLOW_HOST=1 overrides; a hosted GitHub runner is a throwaway VM and is let through)" >&2; exit 2; fi
W="$(mktemp -d "${TMPDIR:-/tmp}/service-java-selftest.XXXXXX")"; trap 'rm -rf "$W"' EXIT
# a helper that is not defined ("command not found", status 127) must FAIL the suite, never be swallowed: the ERR trap is inherited by subshells, command
# substitutions and pool jobs (set -E) and appends to a file by an absolute path, which the end of the run turns into a failure
set -E
HARNESS_CNF="$W/harness-cnf"
# shellcheck disable=SC2154  # assigned inside the trap string
trap '__cnf_rc=$?; if [ "$__cnf_rc" = 127 ]; then echo "line $LINENO: $BASH_COMMAND" >>"$HARNESS_CNF"; fi' ERR
# ONE pristine fixture, without any cache or build output; every case copies this, never the live template.
FIX="$W/fixture"; mkdir "$FIX"; ( cd "$TPL" && tar -c --exclude=.gradle-home --exclude=.gradle --exclude=build --exclude=.git --exclude=.jqwik-database . ) | ( cd "$FIX" && tar -x )
pass=0; failed=0
ok() { pass=$((pass + 1)); }
bad() { failed=$((failed + 1)); echo "FAIL $1"; }
sj_out="$(sj_ownership "$HERE/service-java-selftest-core.sh")" || bad "ownership: $sj_out"

U="$W/u0"
# sub1_ <text> <old> <new>: REPLY = text with the first literal old replaced (bash 3.2's ${t/"old"/new} is pathologically slow on file-sized texts under UTF-8; prefix/suffix cuts are not).
sub1_() { case $1 in *"$2"*) REPLY=${1%%"$2"*}$3${1#*"$2"};; *) REPLY=$1;; esac; }
fresh() { rm -rf "$U"; cp -R "$FIX" "$U"; }
# sub FILE OLD NEW [all]: literal replace; returns 1 when OLD is absent (a vacuous mutation).
# python3 on BYTES: a prefix/suffix cut costs seconds per call on a file-sized text under bash 3.2 (unit-check.sh is ~120 KB; the cost grows with the text)
sub() { local f="$U/$1"
  python3 -B -I -c '
import os, sys
f, old, new = os.fsencode(sys.argv[1]), os.fsencode(sys.argv[2]), os.fsencode(sys.argv[3])
body = open(f, "rb").read().rstrip(b"\n")
if old not in body:
    sys.stderr.write("mutation anchor not found in %s: %s\n" % (sys.argv[4], sys.argv[2])); sys.exit(1)
body = body.replace(old, new) if sys.argv[5] else body.replace(old, new, 1)
open(f, "wb").write(body + b"\n")
' "$f" "$2" "$3" "$1" "${4:-}"; }
runcheck() { timeout 60 "$CHECK" "$U" 2>&1 || true; }
# sel RULE: is RULE selected? SELFTEST_ONLY unset = every rule; else a comma list of rules (the wrapper suites service-java-selftest-{a,b,c}.sh each own a list).
# `unscoped` names the cases that belong to no rule (the shipped-preflight byte copy, the declared-set parser, the read-only mode, native mode).
sel() { [ -z "${SELFTEST_ONLY:-}" ] && return 0; case ",$SELFTEST_ONLY," in *",$1,"*) return 0;; esac; return 1; }

fresh; out="$(runcheck)"
if [ "$out" = "service-java-check: ok" ]; then ok; else bad "control: the template is not green: $out"; fi

# Cases run in parallel batches of SELFTEST_JOBS (16), each in its own copy ($W/cN) with its verdict in $W/rN.
n=0
batch() { n=$((n + 1)); if [ $((n % ${SELFTEST_JOBS:-16})) -eq 0 ]; then wait; rm -rf "$W"/c[0-9]* "$W"/guh*; fi; }
# mut RULE NAME MESSAGE-REGEX FILE OLD NEW [all]
mut() { local unit="$1" name="$2" msg="$3" rule="${1%%.*}"; shift 3
  sel "$unit" || return 0
  batch; local id=$n
  ( U="$W/c$id"; fresh
    if ! sub "$@"; then echo "FAIL $name: mutation did not apply" >"$W/r$id"; exit 0; fi
    out="$(runcheck)"
    if grep -Eq "^FAIL $rule: .*$msg" <<<"$out"; then echo ok >"$W/r$id"; else echo "FAIL $name stayed green or lost its message ($rule / $msg): $(head -c 300 <<<"$out")" >"$W/r$id"; fi ) & }
# mutfn RULE NAME MESSAGE-REGEX SHELL-FUNCTION: the function edits $U and must return 0 when it applied
mutfn() { local unit="$1" name="$2" msg="$3" fn="$4" rule="${1%%.*}"
  sel "$unit" || return 0
  batch; local id=$n
  ( U="$W/c$id"; fresh
    if ! "$fn"; then echo "FAIL $name: mutation did not apply" >"$W/r$id"; exit 0; fi
    out="$(runcheck)"
    if grep -Eq "^FAIL $rule: .*$msg" <<<"$out"; then echo ok >"$W/r$id"; else echo "FAIL $name stayed green or lost its message ($rule / $msg): $(head -c 300 <<<"$out")" >"$W/r$id"; fi ) & }

m_rm_dockerignore() { [ -f "$U/.dockerignore" ] && rm "$U/.dockerignore"; }
m_jar_tamper() { [ -f "$U/gradle/wrapper/gradle-wrapper.jar" ] && printf 'x' >>"$U/gradle/wrapper/gradle-wrapper.jar"; }
m_lock_range() { [ -f "$U/gradle.lockfile" ] && printf 'org.example:thing:[1.0,2.0)=compileClasspath\n' >>"$U/gradle.lockfile"; }
m_lock_drop_api() { [ -f "$U/gradle.lockfile" ] && grep -v 'io.opentelemetry:opentelemetry-api:' "$U/gradle.lockfile" >"$W/l" && mv "$W/l" "$U/gradle.lockfile"; }
m_lock_drop_all() { [ -f "$U/gradle.lockfile" ] && printf 'empty=\n' >"$U/gradle.lockfile"; }
m_verif_drop_sha() { [ -f "$U/gradle/verification-metadata.xml" ] && python3 -I -B -c '
import re,sys
p=sys.argv[1]; s=open(p).read(); n=re.sub(r"<sha256 value=\"[0-9a-f]{64}\"", "<sha256 value=\"zz\"", s, count=1)
assert n != s; open(p,"w").write(n)' "$U/gradle/verification-metadata.xml"; }
m_verif_trusted() { [ -f "$U/gradle/verification-metadata.xml" ] && python3 -I -B -c '
import sys
p=sys.argv[1]; s=open(p).read(); n=s.replace("</configuration>","<trusted-artifacts><trust group=\".*\" regex=\"true\"/></trusted-artifacts></configuration>",1)
assert n != s; open(p,"w").write(n)' "$U/gradle/verification-metadata.xml"; }
m_verif_doctype() { [ -f "$U/gradle/verification-metadata.xml" ] && printf '<!DOCTYPE x [<!ENTITY a "b">]>\n' | cat - "$U/gradle/verification-metadata.xml" >"$W/v" && mv "$W/v" "$U/gradle/verification-metadata.xml"; }
m_verif_drop_component() { [ -f "$U/gradle/verification-metadata.xml" ] && python3 -I -B -c '
import re,sys
p=sys.argv[1]; s=open(p).read(); n=re.sub(r"<component group=\"io.micrometer\"[^>]*name=\"micrometer-core\".*?</component>", "", s, count=1, flags=re.S)
assert n != s; open(p,"w").write(n)' "$U/gradle/verification-metadata.xml"; }
m_secret() { printf '%s%s\n' '-----BEGIN RSA PRIVA' 'TE KEY-----' >"$U/src/main/java/key.txt"; }
m_no_zone() { rm -rf "$U/src/main/java/service/orchestration"; }


# files
mutfn files "missing .dockerignore" "missing .dockerignore" m_rm_dockerignore
# wrapper-pin
mut wrapper-pin "short distribution checksum" "distributionSha256Sum" gradle/wrapper/gradle-wrapper.properties 'distributionSha256Sum=4f2135b7' 'distributionSha256Sum=4f21'
mut wrapper-pin "no checksum key" "distributionSha256Sum" gradle/wrapper/gradle-wrapper.properties 'distributionSha256Sum=' 'distributionSha256SumX='
mut wrapper-pin "-all.zip" "exact https -bin.zip" gradle/wrapper/gradle-wrapper.properties '-bin.zip' '-all.zip'
mut wrapper-pin "http url" "exact https -bin.zip" gradle/wrapper/gradle-wrapper.properties 'distributions/gradle' 'distributions/../gradle'
mut wrapper-pin "url not validated" "validateDistributionUrl" gradle/wrapper/gradle-wrapper.properties 'validateDistributionUrl=true' 'validateDistributionUrl=false'
mut wrapper-pin "jar checksum drift" "differs from image.lock" image.lock 'WRAPPER_JAR_SHA256=6' 'WRAPPER_JAR_SHA256=7'
mutfn wrapper-pin "wrapper jar tampered" "differs from image.lock" m_jar_tamper
# exact-pins
mut exact-pins "range version" "version otel" gradle/libs.versions.toml 'otel = "1.68.0"' 'otel = "[1.68,)"'
mut exact-pins "latest version" "version junit" gradle/libs.versions.toml 'junit = "6.1.3"' 'junit = "latest"'
mut exact-pins "plus version" "version micrometer" gradle/libs.versions.toml 'micrometer = "1.18.0"' 'micrometer = "1.+"'
mut exact-pins "plugin dynamic" "plugin errorprone" gradle/libs.versions.toml 'version = "5.1.1"' 'version = "5.+"'
mut exact-pins "inline library version" "library jqwik" gradle/libs.versions.toml 'jqwik = { module = "net.jqwik:jqwik", version.ref = "jqwik" }' 'jqwik = { module = "net.jqwik:jqwik", version = "latest.release" }'
mut exact-pins "catalog garbled" "does not parse" gradle/libs.versions.toml '[versions]' '[versions'
# build-no-version
mut build-no-version "inline coordinate" "coordinate with a version" build.gradle.kts '    implementation(libs.otel.api)' '    implementation("com.example:thing:1.0.0")'
mut build-no-version "mavenLocal" "mavenLocal" settings.gradle.kts '        mavenCentral()
    }
}

dependencyResolutionManagement' '        mavenCentral()
        mavenLocal()
    }
}

dependencyResolutionManagement'
mut build-no-version "http repository" "plain-http" settings.gradle.kts 'repositories {
        mavenCentral()
    }
}' 'repositories {
        maven { url = uri("http://repo.example.invalid/m2") }
    }
}'
# locking
mut locking "locking off" "lockAllConfigurations" build.gradle.kts 'lockAllConfigurations()' '// lockAllConfigurations()'
mutfn locking "range in lockfile" "not group:artifact:version" m_lock_range
mutfn locking "library missing from lock" "not in gradle.lockfile" m_lock_drop_api
mutfn locking "empty lockfile" "pins only" m_lock_drop_all
# verification
mut verification "metadata off" "verify-metadata" gradle/verification-metadata.xml '<verify-metadata>true</verify-metadata>' '<verify-metadata>false</verify-metadata>'
mutfn verification "checksum not hex" "lacks a 64-hex sha256" m_verif_drop_sha
mutfn verification "trusted-artifacts wildcard" "trusted-artifacts" m_verif_trusted
mutfn verification "doctype refused" "DOCTYPE" m_verif_doctype
mutfn verification "locked artifact lacks checksum" "has no checksum entry" m_verif_drop_component
# toolchain
mut toolchain "java 21" "JavaLanguageVersion" build.gradle.kts 'JavaLanguageVersion.of(25)' 'JavaLanguageVersion.of(21)'
mut toolchain "jdk image 21" "eclipse-temurin:25" image.lock 'JDK_IMAGE=eclipse-temurin:25-jdk@' 'JDK_IMAGE=eclipse-temurin:21-jdk@'
# image-digest
mut image-digest "floating JDK image" "JDK_IMAGE is not name@sha256" image.lock 'JDK_IMAGE=eclipse-temurin:25-jdk@sha256:eb239215d8ac266fa3bee3a79b24274dcfb53ce7e762d24d2147685435b1aaec' 'JDK_IMAGE=eclipse-temurin:25-jdk'
mut image-digest "latest tag" "uses latest" image.lock 'OSV_IMAGE=ghcr.io/google/osv-scanner:v2.7.1@' 'OSV_IMAGE=ghcr.io/google/osv-scanner:latest@'
mut image-digest "short digest" "RUNTIME_IMAGE is not name@sha256" image.lock 'distroless/java25-debian13:nonroot@sha256:4618e7a1a1f5177222985347e1ffd503076f6be5837b89c8fd02800bd8551bde' 'distroless/java25-debian13:nonroot@sha256:4618e7a1'
mut image-digest "key missing" "lacks OSV_IMAGE" image.lock 'OSV_IMAGE=' 'OSV_IMAG='
mut image-digest "floating FROM" "not digest-pinned" Dockerfile 'FROM ${RUNTIME_IMAGE}' 'FROM gcr.io/distroless/java25-debian13:nonroot'
mut image-digest "FROM from an unlocked arg" "not an ARG backed by image.lock" Dockerfile 'FROM ${RUNTIME_IMAGE}' 'FROM ${OTHER_IMAGE}'
# dockerfile
mut dockerfile "root user" "last USER" Dockerfile 'USER nonroot' 'USER root'
mut dockerfile "USER 0 appended" "no stage may switch to root" Dockerfile 'EXPOSE 8080' 'USER 0
EXPOSE 8080'
mut dockerfile "no user at all" "last USER" Dockerfile 'USER nonroot' '# no user'
mut dockerfile "no oom exit" "ExitOnOutOfMemoryError" Dockerfile '"-XX:+ExitOnOutOfMemoryError", ' ''
mut dockerfile "no ram percentage" "MaxRAMPercentage" Dockerfile '"-XX:MaxRAMPercentage=75", ' ''
mut dockerfile "shell-form entrypoint" "exec-form" Dockerfile 'ENTRYPOINT [' 'ENTRYPOINT java ['
mut dockerfile "ADD url" "ADD of a URL" Dockerfile 'EXPOSE 8080' 'ADD https://example.invalid/x.jar /app/x.jar
EXPOSE 8080'
mut dockerfile "global gradle" "never a global gradle" Dockerfile 'RUN ./gradlew --no-daemon' 'RUN gradle --no-daemon'
mut dockerfile "locks not copied" "gradle.lockfile" Dockerfile 'gradle.lockfile ' ''
mut dockerfile "single stage" "multi-stage" Dockerfile 'FROM ${RUNTIME_IMAGE}' '# FROM ${RUNTIME_IMAGE}'
# targets
mut targets "verify without mutation" "verify must depend on mutation" Makefile 'verify: check-fast mutation sbom audit' 'verify: check-fast sbom audit'
mut targets "verify without check-fast" "verify must depend on check-fast" Makefile 'verify: check-fast mutation sbom audit' 'verify: mutation sbom audit'
mut targets "check-fast without arch test" "check-fast does not run architectureTest" Makefile 'console=plain spotlessCheck architectureTest; rc' 'console=plain spotlessCheck true; rc'
mut targets "check-fast without format" "check-fast does not run spotlessCheck" Makefile 'console=plain spotlessCheck architectureTest; rc' 'console=plain architectureTest; rc'
mut targets "check-fast without preflight" "check-fast must depend on preflight" Makefile 'check-fast: preflight' 'check-fast:'
mut targets "failure swallowed" "ignores failure" unit.mk '$(IN) $(GRADLE) pitest' '$(IN) $(GRADLE) pitest || true'
mut targets "ok line removed" "does not print its final" unit.mk '@echo "architecture: ok"' '@true'
mut targets "mutation without pitest" "mutation must run pitest" unit.mk '$(IN) $(GRADLE) pitest' '$(IN) $(GRADLE) tasks'
# static-analysis
mut static-analysis "NullAway at warning" "NullAway must be raised" build.gradle.kts 'error("NullAway")' 'warn("NullAway")'
mut static-analysis "NullAway packages" "AnnotatedPackages" build.gradle.kts '"NullAway:AnnotatedPackages", "service"' '"NullAway:AnnotatedPackages", "other"'
mut static-analysis "no -Werror" "-Werror" build.gradle.kts '"-Werror", ' ''
mut static-analysis "no google-java-format" "Spotless" build.gradle.kts 'googleJavaFormat(' 'eclipse('
mut static-analysis "threshold 10" "mutationThreshold" build.gradle.kts 'mutationThreshold = 85' 'mutationThreshold = 10'
mut static-analysis "threshold removed" "mutationThreshold" build.gradle.kts 'mutationThreshold = 85' 'threads = 1'
mut static-analysis "pit plugin dropped" "PIT plugin" build.gradle.kts 'alias(libs.plugins.pitest)' ''
# forbidden-deps
mut forbidden-deps "spring in the catalog" "forbidden list" gradle/libs.versions.toml '[plugins]' 'spring = { module = "org.springframework.boot:spring-boot-starter-web", version = "3.5.0" }

[plugins]'
mut forbidden-deps "lombok" "forbidden list" gradle/libs.versions.toml '[plugins]' 'lombok = { module = "org.projectlombok:lombok", version = "1.18.40" }

[plugins]'
mut forbidden-deps "junit4" "forbidden list" gradle/libs.versions.toml '[plugins]' 'junit4 = { module = "junit:junit", version = "4.13.2" }

[plugins]'
# zones
mut zones "core imports the shell" "core imports service.shell" src/main/java/service/core/Ledger.java 'package service.core;' 'package service.core;

import service.shell.Config;'
mut zones "core imports a vendor" "core imports io.opentelemetry" src/main/java/service/core/Event.java 'package service.core;' 'package service.core;

import io.opentelemetry.api.trace.Span;'
mut zones "core uses a clock" "I/O, clock or floating point" src/main/java/service/core/Event.java 'return !id.isEmpty()' 'return System.currentTimeMillis() > 0 && !id.isEmpty()'
mut zones "core uses double" "I/O, clock or floating point" src/main/java/service/core/Event.java 'public boolean valid() {' 'public boolean valid() { double d = 0.5;'
mut zones "orchestration imports the shell" "orchestration imports service.shell" src/main/java/service/orchestration/LedgerService.java 'import java.util.Locale;' 'import java.util.Locale;
import service.shell.Config;'
mut zones "orchestration imports a vendor" "orchestration imports io.micrometer" src/main/java/service/orchestration/LedgerService.java 'import java.util.Locale;' 'import java.util.Locale;
import io.micrometer.core.instrument.Counter;'
mut zones "orchestration imports java.io" "orchestration imports java.io" src/main/java/service/orchestration/EventStore.java 'import service.core.Event;' 'import java.io.IOException;
import service.core.Event;'
mut zones "NullMarked dropped" "NullMarked" src/main/java/service/shell/package-info.java '@NullMarked' ''
mutfn zones "zone deleted" "has no source" m_no_zone
# arch-test
mut arch-test "rules unmarked" "fewer than 4 rules" src/test/java/service/architecture/ArchitectureTest.java '@ArchTest' '@Unused' all
mut arch-test "shell rule dropped" "service.shell" src/test/java/service/architecture/ArchitectureTest.java '"service.shell.."' '"service.sh.."' all
mut arch-test "env rule dropped" "environment rule" src/test/java/service/architecture/ArchitectureTest.java 'getenv' 'getenx' all
# env-one-place
mut env-one-place "second env reader" "reads the process environment" src/main/java/service/shell/Logs.java 'public Logs(PrintStream out) {' 'public Logs(PrintStream out) { System.getenv("X");'
mut env-one-place "system property reader" "reads the process environment" src/main/java/service/shell/MemoryStore.java 'public int size() {' 'public int size() { System.getProperty("x");'
mut env-one-place "Config stops reading" "must read System.getenv" src/main/java/service/shell/Config.java 'return from(System.getenv());' 'return from(Map.of());'
# observability
mut observability "metric name grammar" "does not match" observability/emitted-metrics.yaml '- name: svc_commands_total' '- name: commands_total'
mut observability "counter without _total" "must end in _total" observability/emitted-metrics.yaml '- name: svc_commands_total' '- name: svc_commands'
mut observability "open label set" "closed label list" observability/emitted-metrics.yaml 'labels: [command, outcome]' 'labels: any'
mut observability "bad type" "has type" observability/emitted-metrics.yaml 'type: counter' 'type: histogram'
mut observability "span file missing" "is not a file" observability/spans.yaml 'emitted_by: src/main/java/service/orchestration/LedgerService.java' 'emitted_by: src/main/java/service/orchestration/Gone.java'
mut observability "span not in file" "is not named in" observability/spans.yaml '- name: svc.deposit' '- name: svc.deposits'
# alert-rules: literal replacements asserted APPLIED (a mutation that changed nothing is a failure); an honest variant must stay GREEN
# okmut NAME FILE OLD NEW: an honest variant (the literal replacement APPLIES) must stay GREEN; it runs through the same batch pool as mut
okmut() { local name="$1"; shift
  sel alert-rules || return 0
  batch; local id=$n
  ( U="$W/c$id"; fresh
    if ! sub "$@"; then echo "FAIL $name: mutation did not apply" >"$W/r$id"; exit 0; fi
    out="$(runcheck)"
    if [ "$out" = "service-java-check: ok" ]; then echo ok >"$W/r$id"; else echo "FAIL $name: an honest variant went red: $(head -c 300 <<<"$out")" >"$W/r$id"; fi ) & }
AR=observability/alerts/java.rules.yml; AT=observability/alerts/java.rules.test.yml; RB=observability/RUNBOOK.md
# the heading line starts with '#': edit it through rbsub (exactly once), not through sub (which refuses an anchor that opens with a comment character)
rbsub() { python3 -I -B -c '
import sys
f, old, new = sys.argv[1:4]
s = open(f, encoding="utf-8").read()
if s.count(old) != 1: print("anchor occurs %d times: %r" % (s.count(old), old), file=sys.stderr); sys.exit(1)
open(f, "w", encoding="utf-8").write(s.replace(old, new))' "$U/$RB" "$1" "$2"; }
m_rb_gone() { rbsub $'\n## SvcMetricsAbsent\n' $'\n## Gone\n'; }
m_rb_fence() { rbsub $'\n## SvcMetricsAbsent\n' $'\n```\n## SvcMetricsAbsent\n```\n'; }
m_rb_tilde() { rbsub $'\n## SvcMetricsAbsent\n' $'\n~~~\n## SvcMetricsAbsent\n~~~\n'; }
m_rb_closed() { rbsub $'\n## SvcMetricsAbsent\n' $'\n~~~\ncode\n~~~\n## SvcMetricsAbsent\n'; }
mutfn alert-rules "runbook heading removed" "has no ## SvcMetricsAbsent heading" m_rb_gone
mutfn alert-rules "runbook heading only in a code fence" "has no ## SvcMetricsAbsent heading" m_rb_fence
mutfn alert-rules "runbook heading only in a tilde fence" "has no ## SvcMetricsAbsent heading" m_rb_tilde
# okfn NAME SHELL-FUNCTION: the function edits $U (returns 0 when applied) and the check must stay GREEN
okfn() { local name="$1" fn="$2"
  sel alert-rules || return 0
  batch; local id=$n
  ( U="$W/c$id"; fresh
    if ! "$fn"; then echo "FAIL $name: mutation did not apply" >"$W/r$id"; exit 0; fi
    out="$(runcheck)"
    if [ "$out" = "service-java-check: ok" ]; then echo ok >"$W/r$id"; else echo "FAIL $name: an honest variant went red: $(head -c 300 <<<"$out")" >"$W/r$id"; fi ) & }
okfn "runbook heading after a closed fence" m_rb_closed
mut alert-rules "runbook annotation dropped" "SvcMetricsAbsent has no runbook annotation" $AR 'runbook: "RUNBOOK.md#svcmetricsabsent"' 'note: x'
mut alert-rules "runbook anchor of another alert" "SvcMetricsAbsent has no runbook annotation RUNBOOK.md#svcmetricsabsent" $AR 'runbook: "RUNBOOK.md#svcmetricsabsent"' 'runbook: "RUNBOOK.md#svcmetricsfake"'
okmut "single-quoted runbook annotation" $AR 'runbook: "RUNBOOK.md#svcmetricsabsent"' "runbook: 'RUNBOOK.md#svcmetricsabsent'"
mut alert-rules "severity dropped from labels" "SvcMetricsAbsent has no severity" $AR $'absent(svc_build_info)\n        for: 5m\n        labels: {severity: page}' $'absent(svc_build_info)\n        for: 5m\n        labels: {team: x}'
mut alert-rules "severity only under annotations" "SvcMetricsAbsent has no severity" $AR $'absent(svc_build_info)\n        for: 5m\n        labels: {severity: page}\n        annotations:' $'absent(svc_build_info)\n        for: 5m\n        labels: {team: x}\n        annotations:\n          severity: page'
mut alert-rules "rule_files names another file" "rule_files must list exactly java.rules.yml" $AT "- java.rules.yml" '- other.rules.yml'
mut alert-rules "alert without a firing case" "SvcMetricsAbsent has no firing case" $AT $'alertname: SvcMetricsAbsent\n    exp_alerts:\n    - exp_labels:' $'alertname: Other\n    exp_alerts:\n    - exp_labels:'
mut alert-rules "alert without a quiet case" "SvcMetricsAbsent has no quiet case" $AT $'alertname: SvcMetricsAbsent\n    exp_alerts: []' $'alertname: Other\n    exp_alerts: []'
mut alert-rules "the only firing case becomes [ ]" "SvcMetricsAbsent has no firing case" $AT $'alertname: SvcMetricsAbsent\n    exp_alerts:\n    - exp_labels:' $'alertname: SvcMetricsAbsent\n    exp_alerts: [ ]\n  - eval_time: 10m\n    alertname: Other\n    exp_alerts:\n    - exp_labels:'
mut alert-rules "a test item with exp_alerts: null" "has no exp_alerts: add" $AT $'alertname: SvcMetricsAbsent\n    exp_alerts: []' $'alertname: SvcMetricsAbsent\n    exp_alerts: null'
mut alert-rules "a test item with a bare exp_alerts:" "has no exp_alerts: add" $AT $'alertname: SvcMetricsAbsent\n    exp_alerts: []' $'alertname: SvcMetricsAbsent\n    exp_alerts:'
okmut "a quiet case written [ ] with a comment" $AT $'alertname: SvcMetricsAbsent\n    exp_alerts: []' $'alertname: SvcMetricsAbsent\n    exp_alerts: [ ]  # quiet'
okmut "exp_alerts written before alertname" $AT $'- eval_time: 10m\n    alertname: SvcMetricsAbsent\n    exp_alerts: []' $'- eval_time: 10m\n    exp_alerts: []\n    alertname: SvcMetricsAbsent'
m_ar_rm_test() { [ -f "$U/$AT" ] && rm "$U/$AT"; }
m_ar_rm_rules() { [ -f "$U/$AR" ] && rm "$U/$AR"; }
m_ar_rm_dir() { [ -d "$U/observability/alerts" ] && rm -rf "$U/observability/alerts"; }
m_ar_stray_alerts() { [ -d "$U/observability/alerts" ] && printf 'x\n' >"$U/observability/alerts/extra.txt"; }
m_ar_stray_obs() { [ -d "$U/observability" ] && printf 'x\n' >"$U/observability/notes.md"; }
m_ar_rm_runbook() { [ -f "$U/$RB" ] && rm "$U/$RB"; }
mutfn alert-rules "rules file without its test" "has no sibling java.rules.test.yml" m_ar_rm_test
mutfn alert-rules "test file without its rules" "has no sibling rules file" m_ar_rm_rules
mutfn alert-rules "alerts directory deleted" "ships alert rules" m_ar_rm_dir
mutfn alert-rules "stray file in observability/alerts" "extra.txt is not" m_ar_stray_alerts
mutfn alert-rules "stray file in observability" "notes.md is outside the allowlist" m_ar_stray_obs
mutfn alert-rules "RUNBOOK deleted" "RUNBOOK.md is missing" m_ar_rm_runbook
mut alert-rules "promtool tag latest" "prometheus.tag must not be latest" observability/image.lock 'prometheus.tag = v3.16.0' 'prometheus.tag = latest'
mut alert-rules "promtool digest not sha256" "prometheus.digest is not sha256" observability/image.lock 'prometheus.digest = sha256:' 'prometheus.digest = md5:'
mut alert-rules "rule selects an undeclared series" "selects svc_build_infox, which emitted-metrics.yaml does not declare" $AR 'absent(svc_build_info)' 'absent(svc_build_infox)'
mut alert-rules "series no longer declared" "selects svc_build_info, which emitted-metrics.yaml does not declare" observability/emitted-metrics.yaml '- name: svc_build_info' '- name: svc_build_infox'
mut alert-rules "required-metrics bullet dropped" "svc_build_info, which README's required-metrics list does not name" README.md $'- `svc_build_info`\n' ''
mut alert-rules "required metric no rule selects" "lists svc_ledger_balance_minor as required but no rule selects it" README.md $'- `svc_build_info`\n' $'- `svc_build_info`\n- `svc_ledger_balance_minor`\n'
mut alert-rules "README alert row dropped" "README alert table has no row for SvcMetricsAbsent" README.md $'| SvcMetricsAbsent | `svc_build_info` | page |\n' ''
mut alert-rules "README alert row for a ghost alert" "README alert table names SvcGhost, which no rule defines" README.md '| SvcMetricsAbsent |' '| SvcGhost |'
mut alert-rules "README row series differ" "the series of SvcMetricsAbsent differ" README.md '| SvcMetricsAbsent | `svc_build_info` |' '| SvcMetricsAbsent | `svc_commands_total` |'
mut alert-rules "README row severity differs" "the severity of SvcMetricsAbsent is warning" README.md '| SvcMetricsAbsent | `svc_build_info` | page |' '| SvcMetricsAbsent | `svc_build_info` | warning |'
m_ar_double_page() { python3 -I -B -c '
import sys
f = sys.argv[1]
s = open(f, encoding="utf-8").read()
i = s.index("- alert: SvcJournalAppendFailing"); j = s.index("- alert:", i + 5) if "- alert:" in s[i + 5:] else len(s)
k = s.index("- alert: SvcCommandsInvalidRatioHigh"); k2 = s.index("- alert:", k + 5) if "- alert:" in s[k + 5:] else len(s)
blk = s[k:k2]
nb = blk.replace("outcome=\"invalid\"", "outcome=\"failed\"").replace("severity: warning", "severity: page")
if nb == blk or "failed" not in nb: sys.exit(1)
open(f, "w", encoding="utf-8").write(s[:k] + nb + s[k2:])' "$U/$AR"; }
mutfn alert-rules "two page alerts select the failed series" "both page and select the same series" m_ar_double_page
# endpoints
mut endpoints "no readiness route" "no /readyz route" src/main/java/service/shell/HttpApi.java '"/readyz"' '"/ready"' all
mut endpoints "no metrics route" "no /metrics route" src/main/java/service/shell/HttpApi.java '"/metrics"' '"/metric"' all
mut endpoints "drain not before stop" "before stopping the listener" src/main/java/service/shell/Main.java 'api.drainStart();
      try {' 'try {'
mut endpoints "no shutdown hook" "no shutdown hook" src/main/java/service/shell/Main.java 'addShutdownHook' 'addHook'
mut endpoints "propagator not wired" "trace propagation" src/main/java/service/shell/Observability.java 'W3CTraceContextPropagator' 'Other' all
# production-yaml
mut production-yaml "test id missing member" "missing member" production.yaml 'anySequenceConservesAndNeverGoesNegative' 'noSuchMember'
mut production-yaml "test id missing file" "missing file" production.yaml 'core/LedgerTest.java::anUncovered' 'core/Gone.java::anUncovered'
mut production-yaml "wrong gate" "gates must be" production.yaml 'presubmit: "make verify"' 'presubmit: "make check-fast"'
mut production-yaml "wrong language" "service.language" production.yaml 'language: java' 'language: node'
# secrets / gitignore
mutfn secrets "key material" "key material" m_secret
mut gitignore "build not ignored" "lacks build/" .gitignore 'build/' 'bld/'
mut gitignore "gradle home not ignored" "lacks .gradle-home/" .gitignore '.gradle-home/' ''


# build-files / build-argv / suppressions
m_extra_settings() { printf 'rootProject.name = "x"\n' >"$U/sub.settings.gradle.kts"; }
m_init_script() { mkdir -p "$U/init.d" && printf 'x\n' >"$U/init.d/x.gradle"; }
m_nested_catalog() { mkdir -p "$U/src/main/java/service/shell/x" && printf '[versions]\n' >"$U/src/main/java/service/shell/x/libs.versions.toml"; }
m_extra_gate() { printf '#!/bin/sh\n' >"$U/gates/extra.sh"; }
mutfn build-files "extra settings script" "unpinned build-relevant file|extra Gradle script" m_extra_settings
mutfn build-files "init script" "unpinned build-relevant file" m_init_script
mutfn build-files "nested catalog" "unpinned build-relevant file" m_nested_catalog
mutfn build-files "extra gate script" "unpinned gate script" m_extra_gate
mut build-files "subproject include" "includes a subproject" settings.gradle.kts 'rootProject.name' 'include("sub")
rootProject.name'
m_rm_jqwik() { rm "$U/src/test/resources/jqwik.properties"; }
mutfn build-files "pinned file removed" "pinned build file is missing" m_rm_jqwik
mut build-argv "-D property" "not on the allowlist" unit.mk '$(IN) $(GRADLE) spotlessCheck compileJava' '$(IN) $(GRADLE) -Dorg.gradle.dependency.verification=off spotlessCheck compileJava'
mut build-argv "-x task" "not on the allowlist" Makefile 'spotlessCheck architectureTest; rc=$$?' 'spotlessCheck architectureTest -x spotlessCheck; rc=$$?'
mut build-argv "verification lenient" "not on the allowlist" unit.mk '$(IN) $(GRADLE) pitest' '$(IN) $(GRADLE) --dependency-verification=lenient pitest'
mut build-argv "offline dropped" "offline-test must" unit.mk 'GRADLE_OFFLINE=1 $(IN) $(GRADLE) --offline' 'GRADLE_OFFLINE=1 $(IN) $(GRADLE)'
mut build-argv "|| : swallow" "swallows a failure" unit.mk '$(IN) $(GRADLE) pitest' '$(IN) $(GRADLE) pitest || :'
mut build-argv "Dockerfile -x test" "not on the allowlist" Dockerfile 'installDist' 'installDist -x pitest'
mut build-argv "GRADLE var widened" "GRADLE variable carries extra" unit.mk 'GRADLE := ./gradlew --no-daemon --console=plain' 'GRADLE := ./gradlew --no-daemon --console=plain --no-verify'
mut suppressions "SuppressWarnings all" "not the pinned use" src/main/java/service/core/Outcome.java 'public enum Outcome {' '@SuppressWarnings("all")
public enum Outcome {'
mut suppressions "qualified SuppressWarnings" "not the pinned use" src/main/java/service/core/Outcome.java 'public enum Outcome {' '@java.lang.SuppressWarnings("NullAway")
public enum Outcome {'
mut suppressions "spotless off pragma" "tool pragma" src/main/java/service/core/Outcome.java 'public enum Outcome {' '// spotless:off
public enum Outcome {'
mut suppressions "analysis disabled in build" "weakens the analysis" build.gradle.kts 'disableWarningsInGeneratedCode = true' 'disableWarningsInGeneratedCode = true
        disable("StringSplitter")'
mut zones "reflection in core" "reflection, class loading" src/main/java/service/core/Outcome.java 'public enum Outcome {' 'public enum Outcome {
  ;
  static Object zz() throws Exception { return Class.forName("x"); }'
# pinned infrastructure, dependencies block, build outputs, ascii, workflow paths, more suppressions
mut pinned-infrastructure "Makefile target-specific env" "Makefile differs from its pin" Makefile 'check-fast: preflight' 'check-fast: export GRADLE_OPTS=-Dx
check-fast: preflight'
mut pinned-infrastructure "unit.mk exit 0" "unit.mk differs from its pin" unit.mk '$(IN) $(GRADLE) spotlessApply' '$(IN) $(GRADLE) spotlessApply; exit 0'
mut pinned-infrastructure "Dockerfile RUN chain" "Dockerfile differs from its pin" Dockerfile 'installDist' 'installDist; sed -i s/a/b/ build.gradle.kts'
mut pinned-infrastructure "workflow shell override" "java-unit.yml differs from its pin" .github/workflows/java-unit.yml 'run: make check-fast' 'shell: true {0}
        run: make check-fast'
mut pinned-infrastructure "workflow continue-on-error" "java-unit.yml differs from its pin" .github/workflows/java-unit.yml '    timeout-minutes: 25' '    timeout-minutes: 25
    continue-on-error: true'
mut pinned-infrastructure "workflow env MAKEFLAGS" "java-unit.yml differs from its pin" .github/workflows/java-unit.yml 'permissions:
  contents: read' 'permissions:
  contents: read
env:
  MAKEFLAGS: -i'
mut pinned-infrastructure "workflow secrets" "java-unit.yml differs from its pin" .github/workflows/java-unit.yml 'persist-credentials: false' 'persist-credentials: ${{ secrets.X }}'
mut pinned-infrastructure "workflow unpinned action" "java-unit.yml differs from its pin" .github/workflows/java-unit.yml 'actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683 # v4.2.2' 'actions/checkout@v4'
mut pinned-infrastructure "workflow if false" "java-unit.yml differs from its pin" .github/workflows/java-unit.yml '    needs: check-fast
    runs-on: ubuntu-latest' '    needs: check-fast
    if: false
    runs-on: ubuntu-latest'
mut pinned-infrastructure "in-jdk forwards env" "in-jdk.sh differs from its pin" gates/in-jdk.sh '-e HOME=/gradle-home' '-e HOME=/gradle-home -e JAVA_TOOL_OPTIONS=-Dx'
mut pinned-infrastructure "gradle.properties verification off" "gradle.properties differs from its pin" gradle.properties 'org.gradle.daemon=false' 'org.gradle.daemon=false
org.gradle.dependency.verification=off'
mut pinned-infrastructure "settings extra repository" "settings.gradle.kts differs from its pin" settings.gradle.kts 'gradlePluginPortal()' 'gradlePluginPortal()
        maven("https://x.invalid/m")'
mut pinned-infrastructure "wrapper properties" "gradle-wrapper.properties differs from its pin" gradle/wrapper/gradle-wrapper.properties 'validateDistributionUrl=true' 'validateDistributionUrl=true
# x'
mut pinned-infrastructure "gradlew edited" "gradlew differs from its pin" gradlew 'exec "$JAVACMD"' 'echo hi; exec "$JAVACMD"'
mut pinned-infrastructure "gradlew.bat edited" "gradlew.bat differs from its pin" gradlew.bat '@rem' '@rem x'
mut pinned-infrastructure "image.lock digest bumped" "image.lock differs from its pin" image.lock 'v2.7.1@' 'v2.7.2@'
mut pinned-infrastructure "build file compiler flag" "build.gradle.kts differs from its pin" build.gradle.kts '"-parameters"' '"-parameters", "-nowarn"'
mut pinned-infrastructure "build file test exclusion" "build.gradle.kts differs from its pin" build.gradle.kts 'exclude("service/architecture/**")' 'exclude("service/**")'
mut pinned-infrastructure "build file apply from" "build.gradle.kts differs from its pin" build.gradle.kts 'group = "service"' 'apply(from = "x.gradle")
group = "service"'
mut pinned-infrastructure "dockerignore edited" ".dockerignore differs from its pin" .dockerignore 'build/' 'bld/'
mut pinned-infrastructure "jqwik properties" "jqwik.properties differs from its pin" src/test/resources/jqwik.properties 'defaultTries = 200' 'defaultTries = 1'
mut dependencies-block "files() dependency" "outside the allowed grammar" build.gradle.kts '    implementation(libs.otel.api)' '    implementation(files("libs/x.jar"))'
mut dependencies-block "statement smuggled" "outside the allowed grammar" build.gradle.kts '    implementation(libs.otel.api)' '    implementation(libs.otel.api); System.setProperty("a", "b")'
mut dependencies-block "constraints block" "outside the allowed grammar" build.gradle.kts '    implementation(libs.otel.api)' '    constraints { implementation("a:b:1") }
    implementation(libs.otel.api)'
m_tracked() { (cd "$U" && git init -q . && mkdir -p build && echo x >build/x.class && git add -f build/x.class) >/dev/null 2>&1; }
m_gendir() { mkdir -p "$U/src/main/java/service/generated"; }
m_buildsrc() { mkdir -p "$U/buildSrc" && echo x >"$U/buildSrc/x.txt"; }
mutfn build-outputs "tracked build output" "tracked build output" m_tracked
mutfn build-outputs "generated-code directory" "generated-code directory" m_gendir
mut build-outputs "generated-by marker" "generated-code marker" src/main/java/service/core/Outcome.java 'public enum Outcome {' '// Generated by a tool
public enum Outcome {'
mut build-outputs "@Generated annotation" "generated-code marker" src/main/java/service/core/Outcome.java 'public enum Outcome {' '@javax.annotation.processing.Generated("x")
public enum Outcome {'
mut ascii "unicode letter in source" "non-ASCII" src/main/java/service/core/Outcome.java 'public enum Outcome {' 'public enum Outcome { // caf'"$(printf '\xc3\xa9')"
mut ascii "zero-width space" "non-ASCII" README.md '# <SERVICE>' '# <SERVICE>'"$(printf '\xe2\x80\x8b')"
mut workflow-paths "path dropped from both triggers" "would not trigger" .github/workflows/java-unit.yml '      - "unit.mk"
' '' all
mut workflow-paths "triggers differ" "differ" .github/workflows/java-unit.yml '      - "image.lock"
      - "production.yaml"' '      - "production.yaml"'
# a schedule: the anchor is asserted to occur exactly once in the template workflow (so the insertion applies exactly once); the unmutated control above is the honest variant
[ "$(grep -c '^  workflow_call:$' "$TPL/.github/workflows/java-unit.yml")" = 1 ] || bad "schedule mutation: the anchor does not occur exactly once in the workflow"
mut workflow-paths "a schedule is defined" "defines a schedule" .github/workflows/java-unit.yml '  workflow_call:
    inputs:' '  schedule:
    - cron: "1 2 * * *"
  workflow_call:
    inputs:'
mut suppressions "unicode-escape spelling" "unicode escape" src/main/java/service/core/Outcome.java 'public enum Outcome {' '@\u0053uppressWarnings("all")
public enum Outcome {'
mut suppressions "meta-annotation declaration" "annotation declaration" src/main/java/service/core/Outcome.java 'public enum Outcome {' '@interface Quiet {}
public enum Outcome {'
mut suppressions "qualified @Disabled" "disabled" src/test/java/service/core/LedgerTest.java '  @Test' '  @org.junit.jupiter.api.Disabled
  @Test'
mut suppressions "Assumptions guard" "assumption-guarded" src/test/java/service/core/LedgerTest.java 'class LedgerTest {' 'class LedgerTest { static void x() { org.junit.jupiter.api.Assumptions.assumeTrue(false); }'
mut suppressions "SuppressWarnings from a constant" "not the pinned use" src/main/java/service/shell/HttpApi.java '@SuppressWarnings("deprecation")' '@SuppressWarnings(HttpApi.QUIET)'
mut suppressions "NullUnmarked package" "suppression annotation" src/main/java/service/shell/package-info.java '@NullMarked' '@NullUnmarked'
mut suppressions "formatter pragma" "tool pragma" src/main/java/service/core/Outcome.java 'public enum Outcome {' '/* @formatter:off */
public enum Outcome {'
mut suppressions "NOPMD pragma" "tool pragma" src/main/java/service/core/Outcome.java 'public enum Outcome {' '// NOPMD
public enum Outcome {'
mutfn build-files "buildSrc directory" "included-build directory" m_buildsrc
mut build-files "includeBuild" "includes a subproject" settings.gradle.kts 'rootProject.name' 'includeBuild("../x")
rootProject.name'

# ---- third pass: closed world, readable, ancestors, tests cannot exit green, purity, lock reach, repositories, base ref, name
stray() { printf 'x\n' >"$U/$1"; }
m_stray_root() { stray notes.txt; }
m_stray_docs_sh() { mkdir -p "$U/docs" && stray docs/run.sh; }
m_stray_src() { stray src/main/java/service/core/notes.txt; }
m_stray_toplevel_java() { mkdir -p "$U/src/main/java/extra" && stray src/main/java/extra/Evil.java; }
m_nested_build() { mkdir -p "$U/src/sub" && printf 'plugins {}\n' >"$U/src/sub/build.gradle.kts"; }
m_nested_props() { mkdir -p "$U/src/sub" && printf 'a=b\n' >"$U/src/sub/gradle.properties"; }
m_script_plugin() { printf '// x\n' >"$U/extra.gradle"; }
m_lombok() { printf 'config.stopBubbling = true\n' >"$U/lombok.config"; }
m_services() { mkdir -p "$U/src/main/resources/META-INF/services" && stray src/main/resources/META-INF/services/x.Y; }
m_appprops() { mkdir -p "$U/src/main/resources" && stray src/main/resources/application.properties; }
m_junitprops() { stray src/test/resources/junit-platform.properties; }
m_mockito() { mkdir -p "$U/src/test/resources/mockito-extensions" && stray src/test/resources/mockito-extensions/org.mockito.plugins.MockMaker; }
m_logback() { stray src/test/resources/logback-test.xml; }
m_verif2() { stray gradle/verification-metadata.json; }
m_toml2() { stray gradle/other.versions.toml; }
m_stray_jar() { printf 'PK' >"$U/lib.jar"; }
m_tracked_skipdir() { (cd "$U" && git init -q . && mkdir -p out && echo x >out/a.txt && git add -f out/a.txt) >/dev/null 2>&1; }
m_tracked_bin() { (cd "$U" && git init -q . && mkdir -p bin && echo x >bin/a.txt && git add -f bin/a.txt) >/dev/null 2>&1; }
mutfn closed-world "stray notes.txt at the root" "notes.txt is neither pinned" m_stray_root
mutfn closed-world "stray script under docs" "docs/run.sh is neither pinned" m_stray_docs_sh
mutfn closed-world "stray text inside a zone" "core/notes.txt is neither pinned" m_stray_src
mutfn closed-world "java outside the three zones" "extra/Evil.java is neither pinned" m_stray_toplevel_java
mutfn closed-world "nested build.gradle.kts" "src/sub/build.gradle.kts is neither pinned.*convention file" m_nested_build
mutfn closed-world "nested gradle.properties" "src/sub/gradle.properties is neither pinned.*convention file" m_nested_props
mutfn closed-world "script plugin" "extra.gradle is neither pinned.*convention file" m_script_plugin
mutfn closed-world "lombok.config" "lombok.config is neither pinned.*convention file" m_lombok
mutfn closed-world "META-INF/services" "META-INF/services/x.Y is neither pinned" m_services
mutfn closed-world "application.properties" "application.properties is neither pinned" m_appprops
mutfn closed-world "junit-platform.properties" "junit-platform.properties is neither pinned" m_junitprops
mutfn closed-world "mockito-extensions" "mockito-extensions/org.mockito.plugins.MockMaker is neither pinned" m_mockito
mutfn closed-world "logback-test.xml" "logback-test.xml is neither pinned" m_logback
mutfn closed-world "second verification metadata" "verification-metadata.json is neither pinned" m_verif2
mutfn closed-world "second version catalog" "other.versions.toml is neither pinned.*convention file" m_toml2
mutfn closed-world "a tracked-or-not jar" "lib.jar is neither pinned.*convention file" m_stray_jar
mutfn closed-world "tracked file in out/" "out/a.txt is tracked inside a directory the walk skips" m_tracked_skipdir
mutfn closed-world "tracked file in bin/" "bin/a.txt is tracked inside a directory the walk skips" m_tracked_bin

m_nonutf8() { mkdir -p "$U/docs" && printf '\xff\xfe\xe9 broken\n' >"$U/docs/a.md"; }
m_nonutf8_java() { printf '\n// \xc3\x28\n' >>"$U/src/main/java/service/core/Outcome.java"; }
m_symlink_file() { ln -s README.md "$U/docs.md"; }
m_symlink_dir() { ln -s src "$U/srclink"; }
m_symlink_src() { ln -s ../../../../../README.md "$U/src/main/java/service/core/Link.java"; }
m_fifo() { mkfifo "$U/pipe"; }
mutfn readable "non-UTF-8 doc fails, is not skipped" "docs/a.md cannot be read as UTF-8" m_nonutf8
mutfn readable "non-UTF-8 source fails, is not skipped" "Outcome.java cannot be read as UTF-8" m_nonutf8_java
mutfn readable "symlink to a file" "docs.md is a symlink" m_symlink_file
mutfn readable "symlink to a directory" "srclink is a symlink" m_symlink_dir
mutfn readable "symlink inside a zone" "Link.java is a symlink" m_symlink_src
mutfn readable "fifo" "pipe is a special file" m_fifo

anc() { local p="$U"; cp -R "$p" "$p.t" && rm -rf "$p" && mkdir -p "$p" && mv "$p.t" "$p/unit" && U="$p/unit"; }
m_anc_settings() { local p="$U"; anc; printf 'rootProject.name = "x"\n' >"$p/settings.gradle.kts"; }
m_anc_props() { local p="$U"; anc; printf 'org.gradle.jvmargs=-Xmx1\n' >"$p/gradle.properties"; }
m_anc_build() { local p="$U"; anc; printf 'plugins {}\n' >"$p/build.gradle.kts"; }
m_anc_dotgradle() { local p="$U"; anc; mkdir "$p/.gradle"; }
m_anc_initd() { local p="$U"; anc; mkdir "$p/init.d"; }
m_anc_past_gitfile() { local p="$U"; anc; mkdir -p "$p/mid" && mv "$p/unit" "$p/mid/unit" && U="$p/mid/unit" && printf 'gitdir: /nowhere\n' >"$p/mid/.git" && printf 'org.gradle.caching=true\n' >"$p/gradle.properties"; }
m_guh() { mkdir -p "$W/guh$n" && printf 'org.gradle.jvmargs=-Xmx1\n' >"$W/guh$n/gradle.properties"; export GRADLE_USER_HOME="$W/guh$n"; }
mutfn ancestors "settings.gradle.kts above" "settings.gradle.kts sits above the unit" m_anc_settings
mutfn ancestors "gradle.properties above" "gradle.properties sits above the unit" m_anc_props
mutfn ancestors "build.gradle.kts above" "build.gradle.kts sits above the unit" m_anc_build
mutfn ancestors ".gradle above" "/.gradle sits above the unit" m_anc_dotgradle
mutfn ancestors "init.d above" "init.d sits above the unit" m_anc_initd
mutfn ancestors "file found past a .git FILE" "gradle.properties sits above the unit" m_anc_past_gitfile
mutfn ancestors "GRADLE_USER_HOME with properties" "GRADLE_USER_HOME holds gradle.properties" m_guh

# tests cannot exit green
T1=src/test/java/service/core/LedgerTest.java
mut test-sources "System.exit in a test" "uses System.exit" $T1 'class LedgerTest {' 'class LedgerTest { static { if (System.nanoTime() < 0) { System.exit(0); } }'
mut test-sources "Runtime.halt in a test" "uses Runtime" $T1 'class LedgerTest {' 'class LedgerTest { static void h() { Runtime.getRuntime().halt(0); }'
mut test-sources "shutdown hook in a test" "uses a shutdown hook" $T1 'class LedgerTest {' 'class LedgerTest { static void h() { Thread t = null; java.lang.Runtime.getRuntime().addShutdownHook(t); }'
mut test-sources "a test calls Main.main" "method named main" $T1 'class LedgerTest {' 'class LedgerTest { static void m() throws Exception { service.shell.Main.main(new String[0]); }'
mut test-sources "a test references a main method" "method named main" $T1 'class LedgerTest {' 'class LedgerTest { static java.util.function.Consumer<String[]> m() { return service.shell.Main::main; }'
mut test-sources "a test starts a jshell" "JDK tool, attach, management" $T1 'class LedgerTest {' 'class LedgerTest { static Object j() { return jdk.jshell.JShell.create(); }'
mut test-sources "a test attaches to a VM" "JDK tool, attach, management" $T1 'class LedgerTest {' 'class LedgerTest { static Object j() throws Exception { return com.sun.tools.attach.VirtualMachine.attach("1"); }'
mut test-sources "a test uses javax.tools" "JDK tool, attach, management" $T1 'class LedgerTest {' 'class LedgerTest { static Object j() { return javax.tools.ToolProvider.getSystemJavaCompiler(); }'
mut test-sources "@Disabled" "uses @Disabled" $T1 'class LedgerTest {' '@org.junit.jupiter.api.Disabled class LedgerTest {'
mut test-sources "Assumptions" "uses Assumptions" $T1 'class LedgerTest {' 'class LedgerTest { static void a() { org.junit.jupiter.api.Assumptions.assumeTrue(false); }'
mut test-sources "assume call" "uses an assume call" $T1 'class LedgerTest {' 'class LedgerTest { static void a() { assumeTrue(false); }'
mut test-sources "@EnabledOnOs" "uses an @Enabled\* condition" $T1 'class LedgerTest {' '@org.junit.jupiter.api.condition.EnabledOnOs(org.junit.jupiter.api.condition.OS.MAC) class LedgerTest {'
mut test-sources "@DisabledIfEnvironmentVariable" "uses (@Disabled|a platform)" $T1 'class LedgerTest {' '@org.junit.jupiter.api.condition.DisabledIfEnvironmentVariable(named = "X", matches = ".*") class LedgerTest {'
mut test-sources "@Tag the build could filter" "uses @Tag" $T1 'class LedgerTest {' '@org.junit.jupiter.api.Tag("slow") class LedgerTest {'
mut test-sources "abstract class holding tests" "abstract class" $T1 'class LedgerTest {' 'abstract class LedgerTest {'
mut test-sources "cited test is not a @Test" "cited test shell/ServiceTest.java::servesHealthReadinessWritesMetricsAndDrains is not a real" src/test/java/service/shell/ServiceTest.java '  @Test
  void servesHealthReadinessWritesMetricsAndDrains' '  void servesHealthReadinessWritesMetricsAndDrains'
mut test-sources "extension import in a test" "JUnit extension surface" src/test/java/service/core/LedgerTest.java 'import org.junit.jupiter.api.Test;' 'import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;'
mut test-sources "extension condition in a test" "JUnit extension surface" src/test/java/service/core/LedgerTest.java 'import org.junit.jupiter.api.Test;' 'import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExecutionCondition;'
mut test-sources "file writer in a test" "a file write" src/test/java/service/core/LedgerTest.java 'import org.junit.jupiter.api.Test;' 'import org.junit.jupiter.api.Test;
import java.io.FileWriter;'
mut test-sources "file writer in the architecture zone" "a file write" src/test/java/service/architecture/TestPurityTest.java 'import org.junit.jupiter.api.Test;' 'import org.junit.jupiter.api.Test;
import java.io.FileWriter;'
mut test-sources "ServiceLoader in a test" "ServiceLoader" src/test/java/service/core/LedgerTest.java 'import org.junit.jupiter.api.Test;' 'import org.junit.jupiter.api.Test;
import java.util.ServiceLoader;'
mut gradle-shape "check-fast runs contributor tests in the purity invocation" "FIRST Gradle invocation" Makefile 'spotlessCheck architectureTest; rc=$$?' 'spotlessCheck architectureTest test; rc=$$?'
mut gradle-shape "check-fast runs the contributor tests on a writable tree" "must set IN_JDK_RO=1" Makefile 'IN_JDK_RO=1 GRADLE_OFFLINE=1 $(IN)' 'GRADLE_OFFLINE=1 $(IN)'
mut gradle-shape "check-fast verdict reads the tree, not the copies" "must give --results" Makefile ' --results "$$snap/results"' ''
mut gradle-shape "check-fast copies the purity results after the contributor tests" "BEFORE the contributor tests run" Makefile 'cp -R $(UNIT_DIR)build/test-results/architectureTest "$$snap/results/architectureTest"' 'true'
mut gradle-shape "architectureTest filter widened to a wildcard" "exactly the five pinned rule classes" build.gradle.kts 'includeTestsMatching("service.architecture.TestPurityTest")' 'includeTestsMatching("service.architecture.*")'
mut gradle-shape "the test task runs the architecture zone" "must exclude service/architecture" build.gradle.kts 'exclude("service/architecture/**")' ''
mut gradle-shape "in-jdk.sh lost the read-only unit mount" "lost its read-only mode" gates/in-jdk.sh '-v "$unit/$e:/work/$e:ro"' '-v "$unit/$e:/work/$e"'
mut gradle-shape "in-jdk.sh lost the throwaway Gradle home" "lost its read-only mode" gates/in-jdk.sh '"$ghrun:/gradle-home"' '"$gh:/gradle-home"'
mut gradle-shape "in-jdk.sh network cut dropped for the test run" "must run the container with --network none" gates/in-jdk.sh 'then net=(--network none); fi' 'then net=(); fi'
mut gradle-shape "check-fast drops GRADLE_OFFLINE on the purity invocation" "invocation 1 of check-fast must set GRADLE_OFFLINE=1" Makefile 'GRADLE_OFFLINE=1 $(IN) ./gradlew' '$(IN) ./gradlew'
mut gradle-shape "check-fast drops GRADLE_OFFLINE on the contributor-test invocation" "invocation 2 of check-fast must set GRADLE_OFFLINE=1" Makefile 'IN_JDK_RO=1 GRADLE_OFFLINE=1 $(IN)' 'IN_JDK_RO=1 $(IN)'
mut gradle-shape "in-jdk.sh mounts the dependency cache writable" "lost its read-only mode" gates/in-jdk.sh '"$gh/caches/modules-2:/ro-dep/modules-2:ro"' '"$gh/caches/modules-2:/ro-dep/modules-2"'
mut gradle-shape "in-jdk.sh mounts the wrapper distribution writable" "lost its read-only mode" gates/in-jdk.sh '-v "$rodist:/gradle-home/$rel:ro"' '-v "$rodist:/gradle-home/$rel"'
mut gradle-shape "in-jdk.sh lost the writable build/ mount" "lost its read-only mode" gates/in-jdk.sh '"$unit/build:/work/build"' '"$unit/build:/work/buildx"'
mut build-argv "in-jdk.sh swallows a failure outside the cleanup trap" "gates/in-jdk.sh swallows a failure" gates/in-jdk.sh 'mkdir -p "$gh"' 'mkdir -p "$gh" || true'
mut gradle-shape "in-jdk.sh keeps the Gradle home when the container fails" "must remove its throwaway Gradle home on every exit" gates/in-jdk.sh 'rc=0; wait "$child" || rc=$?' 'wait "$child"; rc=$?'
m_zone_extra() { printf 'package service.architecture;\n\nclass ZForgeTest {}\n' >"$U/src/test/java/service/architecture/ZForgeTest.java"; }
mutfn gradle-shape "an extra class in the architecture zone" "not one of the five pinned rule classes" m_zone_extra
mut main-purity "main code writes a file" "a file write" src/main/java/service/shell/Config.java 'package service.shell;' 'package service.shell;
class Evil { void w() throws Exception { java.nio.file.Files.writeString(null, null); } }'
mut main-purity "main code exits" "System.exit" src/main/java/service/shell/Config.java 'package service.shell;' 'package service.shell;
class Evil { void w() { System.exit(0); } }'
mut main-purity "main code halts outside Main" "only the pinned Main" src/main/java/service/shell/Config.java 'package service.shell;' 'package service.shell;
class Evil { void w() { Runtime.getRuntime().halt(1); } }'
mut main-purity "main code spawns a process" "a process spawn" src/main/java/service/shell/Config.java 'package service.shell;' 'package service.shell;
class Evil { void w() throws Exception { new ProcessBuilder("true").start(); } }'
mut main-purity "main code opens a writer on a path" "a writer, print stream or scanner" src/main/java/service/shell/Config.java 'package service.shell;' 'package service.shell;
class Evil { Object w() throws Exception { return new java.io.PrintWriter("x"); } }'
mut test-sources "a test rewrites its own source through a PrintWriter on a path" "a writer or scanner built on a file or path" src/test/java/service/core/LedgerTest.java 'import org.junit.jupiter.api.Test;' 'import org.junit.jupiter.api.Test;
class Selfy { Object o = new PrintWriter(SELF, UTF_8); }'
mut test-sources "a PrintStream on a file name" "a writer or scanner built on a file or path" src/test/java/service/core/LedgerTest.java 'import org.junit.jupiter.api.Test;' 'import org.junit.jupiter.api.Test;
class Selfy { Object o = new PrintStream("out.txt"); }'
mut main-purity "main code opens a PrintStream on a path held in a variable" "a writer, print stream or scanner" src/main/java/service/shell/Config.java 'package service.shell;' 'package service.shell;
class Evil { Object w(String t) throws Exception { return new java.io.PrintStream(t, "UTF-8"); } }'
mut main-purity "main code opens a writer on a path built by a call" "a writer, print stream or scanner" src/main/java/service/shell/Config.java 'package service.shell;' 'package service.shell;
class Evil { Object w() throws Exception { return new java.io.PrintWriter(java.nio.file.Path.of("x").toFile()); } }'
mut test-sources "a test opens a writer on a path built by a call" "a writer or scanner built on a file or path" src/test/java/service/core/LedgerTest.java 'import org.junit.jupiter.api.Test;' 'import org.junit.jupiter.api.Test;
class Selfy { Object o = new PrintWriter(Foo.target()); }'
mut gradle-shape "check-fast does not wipe build/ and .gradle/ first" "must wipe build/ and .gradle/" Makefile 'rm -rf $(UNIT_DIR)build $(UNIT_DIR).gradle' 'true'
mut gradle-shape "in-jdk.sh leaves build/classes writable for the contributor tests" "mount build/classes, build/resources" gates/in-jdk.sh 'for sub in classes resources generated libs; do' 'for sub in resources generated libs; do'
# layer 1 (the closed module world of the test JVM) and --offline: each flag removed or widened must be RED
mut gradle-shape "check-fast purity invocation is no longer offline" "invocation 1 of check-fast must run --offline" Makefile '--no-daemon --offline --console=plain spotlessCheck architectureTest' '--no-daemon --console=plain spotlessCheck architectureTest'
mut gradle-shape "check-fast test invocation is no longer offline" "invocation 2 of check-fast must run --offline" Makefile '--no-daemon --offline --console=plain test;' '--no-daemon --console=plain test;'
mut gradle-shape "check-fast lost the cold-cache refusal" "refuse a cold dependency cache" Makefile "run 'make deps' once" "run it once"
mut gradle-shape "the test JVM lost --limit-modules" "exactly one --limit-modules" build.gradle.kts '"--limit-modules=java.base,java.logging,java.net.http,jdk.httpserver,java.xml,java.naming,jdk.unsupported,jdk.crypto.ec",' ''
mut gradle-shape "the test JVM resolves jdk.jshell" "not on the pinned list" build.gradle.kts '--limit-modules=java.base,' '--limit-modules=java.base,jdk.jshell,'
mut gradle-shape "the test JVM resolves jdk.attach" "not on the pinned list" build.gradle.kts '--limit-modules=java.base,' '--limit-modules=java.base,jdk.attach,'
mut gradle-shape "the test JVM resolves jdk.jdi" "not on the pinned list" build.gradle.kts '--limit-modules=java.base,' '--limit-modules=java.base,jdk.jdi,'
mut gradle-shape "the test JVM resolves java.compiler" "not on the pinned list" build.gradle.kts '--limit-modules=java.base,' '--limit-modules=java.base,java.compiler,'
mut gradle-shape "the test JVM resolves jdk.compiler" "not on the pinned list" build.gradle.kts '--limit-modules=java.base,' '--limit-modules=java.base,jdk.compiler,'
mut gradle-shape "the test JVM resolves java.management" "not on the pinned list" build.gradle.kts '--limit-modules=java.base,' '--limit-modules=java.base,java.management,'
mut gradle-shape "the test JVM resolves jdk.management.agent" "not on the pinned list" build.gradle.kts '--limit-modules=java.base,' '--limit-modules=java.base,jdk.management.agent,'
mut gradle-shape "the test JVM resolves java.instrument" "not on the pinned list" build.gradle.kts '--limit-modules=java.base,' '--limit-modules=java.base,java.instrument,'
mut gradle-shape "the test JVM lost -XX:+DisableAttachMechanism" "test task must pass -XX:\+DisableAttachMechanism" build.gradle.kts '        "-XX:+DisableAttachMechanism")' '        "-Xshare:auto")'
mut gradle-shape "architectureTest lost -XX:+DisableAttachMechanism" "architectureTest task must pass" build.gradle.kts '    jvmArgs("-XX:+DisableAttachMechanism")' '    jvmArgs("-Xshare:auto")'
mut gradle-shape "the build re-enables dynamic agent loading" "opens the module world or loads an agent" build.gradle.kts '    exclude("service/architecture/**")' '    exclude("service/architecture/**")
    jvmArgs("-XX:+EnableDynamicAgentLoading")'
mut gradle-shape "the build adds a java agent" "opens the module world or loads an agent" build.gradle.kts '    exclude("service/architecture/**")' '    exclude("service/architecture/**")
    jvmArgs("-javaagent:agent.jar")'
mut gradle-shape "the build adds --add-modules" "opens the module world or loads an agent" build.gradle.kts '    exclude("service/architecture/**")' '    exclude("service/architecture/**")
    jvmArgs("--add-modules=jdk.jshell")'
# layer 4: the text mirror of the bytecode allowlist (main sources)
mut main-purity "main code runs a jshell" "outside the main-code allowlist" src/main/java/service/shell/Config.java 'package service.shell;' 'package service.shell;
class Evil { Object w() { return jdk.jshell.JShell.create(); } }'
mut main-purity "main code imports the attach API" "outside the main-code allowlist" src/main/java/service/shell/Config.java 'package service.shell;' 'package service.shell;
import com.sun.tools.attach.VirtualMachine;
class Evil { Object w() { return VirtualMachine.class; } }'
mut main-purity "main code uses javax.tools" "outside the main-code allowlist" src/main/java/service/shell/Config.java 'package service.shell;' 'package service.shell;
class Evil { Object w() { return javax.tools.ToolProvider.getSystemJavaCompiler(); } }'
mut main-purity "main code uses java.util.spi.ToolProvider" "outside the main-code allowlist" src/main/java/service/shell/Config.java 'package service.shell;' 'package service.shell;
class Evil { Object w() { return java.util.spi.ToolProvider.findFirst("javac"); } }'
mut main-purity "main code uses java.lang.management" "outside the main-code allowlist" src/main/java/service/shell/Config.java 'package service.shell;' 'package service.shell;
class Evil { Object w() { return java.lang.management.ManagementFactory.getPlatformMBeanServer(); } }'
mut main-purity "main code uses java.lang.foreign" "outside the main-code allowlist" src/main/java/service/shell/Config.java 'package service.shell;' 'package service.shell;
class Evil { Object w() { return java.lang.foreign.Arena.global(); } }'
mut main-purity "main code uses ModuleLayer" "a refused java.lang type" src/main/java/service/shell/Config.java 'package service.shell;' 'package service.shell;
class Evil { Object w() { return ModuleLayer.boot(); } }'
mut main-purity "main code uses java.lang.ModuleLayer qualified" "outside the main-code allowlist" src/main/java/service/shell/Config.java 'package service.shell;' 'package service.shell;
class Evil { Object w() { return java.lang.ModuleLayer.boot(); } }'
mut main-purity "main code uses ServiceLoader" "outside the main-code allowlist" src/main/java/service/shell/Config.java 'package service.shell;' 'package service.shell;
class Evil { Object w() { return java.util.ServiceLoader.load(Runnable.class); } }'
mut main-purity "main code has a wildcard import of a JDK package" "wildcard import" src/main/java/service/shell/Config.java 'package service.shell;' 'package service.shell;
import java.sql.*;'
mut main-purity "main code registers a shutdown hook outside Main" "registers a shutdown hook" src/main/java/service/shell/Config.java 'package service.shell;' 'package service.shell;
class Evil { void w() { Runtime.getRuntime().addShutdownHook(null); } }'
# clean row: a string literal that only NAMES a class is not code (the allowlist reads stripped sources)
if sel main-purity; then
  fresh
  if sub src/main/java/service/shell/Config.java 'package service.shell;' 'package service.shell;
class Named { static final String N = "jdk.jshell.JShell and com.sun.tools.attach.VirtualMachine"; }'; then
    out="$(runcheck)"; if grep -q '^FAIL main-purity' <<<"$out"; then bad "main-purity flagged a class name inside a string literal: $(head -c 200 <<<"$out")"; else ok; fi
  else bad "main-purity: the string-literal clean row did not apply"; fi
fi
# self-count: a rule section that reassigns the --only filter silently skips every later rule (the check must say so)
if sel self-count; then
  fresh; stray="$W/stray-check.sh"
  if python3 -I -B - "$CHECK" "$stray" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = "\n# ---- zones"
assert s.count(a) == 1, "zones anchor"
open(sys.argv[2], "w").write(s.replace(a, '\nonly = "gradle-shape"' + a, 1))
PY
  then chmod +x "$stray"; out="$(timeout 60 "$stray" "$U" 2>&1 || true)"
    if grep -Eq '^FAIL self-count: .*reassigned the --only filter' <<<"$out"; then ok; else bad "self-count stray filter stayed green or lost its message: $(head -c 200 <<<"$out")"; fi
  else bad "self-count: the stray-filter mutation did not apply"; fi
  # a rule section that never executes (any cause) is counted: the run reports which rule did not run
  skipped="$W/skipped-check.sh"
  if python3 -I -B - "$CHECK" "$skipped" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = '\nRAN.add("zones")'
assert s.count(a) == 1, "zones marker"
open(sys.argv[2], "w").write(s.replace(a, "", 1))
PY
  then chmod +x "$skipped"; out="$(timeout 60 "$skipped" "$U" 2>&1 || true)"
    if grep -Eq '^FAIL self-count: .*never executed: zones' <<<"$out"; then ok; else bad "self-count skipped rule stayed green or lost its message: $(head -c 200 <<<"$out")"; fi
  else bad "self-count: the skipped-rule mutation did not apply"; fi
  # a rule section that STARTS but never reaches its bottom (early exit, skipped branch, swallowed error) leaves its end marker unset
  early="$W/early-check.sh"
  if python3 -I -B - "$CHECK" "$early" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = '\nRAN_END.add("zones")'
assert s.count(a) == 1, "zones end marker"
open(sys.argv[2], "w").write(s.replace(a, "", 1))
PY
  then chmod +x "$early"; out="$(timeout 60 "$early" "$U" 2>&1 || true)"
    if grep -Eq '^FAIL self-count: .*never reached the end of their section \(.*\): .*zones' <<<"$out"; then ok; else bad "self-count early-exit rule stayed green or lost its message: $(head -c 200 <<<"$out")"; fi
  else bad "self-count: the early-exit mutation did not apply"; fi
fi
mut test-sources "wildcard import of java.nio.file" "wildcard or static import" src/test/java/service/core/LedgerTest.java 'import org.junit.jupiter.api.Test;' 'import org.junit.jupiter.api.Test;
import java.nio.file.*;'
mut test-sources "static import of Files" "wildcard or static import" src/test/java/service/core/LedgerTest.java 'import org.junit.jupiter.api.Test;' 'import org.junit.jupiter.api.Test;
import static java.nio.file.Files.writeString;'
mut test-sources "build tolerates zero tests" "failOnNoDiscoveredTests" build.gradle.kts 'failOnNoDiscoveredTests = true' 'failOnNoDiscoveredTests = false' all
mut test-sources.2 "build filters tags" "filters tags" build.gradle.kts 'useJUnitPlatform()' 'useJUnitPlatform { excludeTags("slow") }'

# the runner's totals, from its XML, against the expected set snapshotted BEFORE the run
mkrep() { local tests="$2" fl="$3" er="$4" sk="$5" names="${6:-all}" dir="$U/build/test-results/$1" cls m; mkdir -p "$dir"
  { printf '<testsuite name="s" tests="%s" skipped="%s" failures="%s" errors="%s">\n' "$tests" "$sk" "$fl" "$er"
    if [ "$names" = all ]; then while read -r cls m; do
        case "$cls" in service.architecture.*) [ "$1" = architectureTest ] || continue ;; *) [ "$1" = test ] || continue ;; esac
        printf '<testcase classname="%s" name="%s()"/>\n' "$cls" "$m"; done <"$EXP"; fi
    printf '</testsuite>\n'; } >"$dir/TEST-s.xml"; }
mutrep() { local name="$1" msg="$2" fn="$3" good="${4:-}"
  sel test-reports || return 0
  batch; local id=$n
  ( U="$W/c$id"; fresh; mkdir -p "$W/sn$id"; "$CHECK" --snapshot "$W/sn$id" "$U" >/dev/null 2>&1; EXP="$W/sn$id/expected.txt"; "$fn"
    if [ -f "$W/sn$id/unit-check.sh" ]; then out="$("$W/sn$id/unit-check.sh" --test-reports --expected "${EXPOVERRIDE:-$EXP}" ${RESULTSDIR:+--results "$RESULTSDIR"} "$U" 2>&1 || true)"; else out="no snapshot copy"; fi
    if [ -n "$good" ]; then
      if [ "$out" = "service-java-check: test-reports ok" ]; then echo ok >"$W/r$id"; else echo "FAIL $name should be green: $(head -c 300 <<<"$out")" >"$W/r$id"; fi
    elif grep -Eq "^FAIL test-reports: .*$msg" <<<"$out"; then echo ok >"$W/r$id"; else echo "FAIL $name stayed green or lost its message (test-reports / $msg): $(head -c 300 <<<"$out")" >"$W/r$id"; fi ) & }
r_good() { mkrep test 10 0 0 0; mkrep architectureTest 3 0 0 0; }
r_zero() { mkrep test 0 0 0 0; mkrep architectureTest 3 0 0 0; }
r_skip() { mkrep test 10 0 0 1; mkrep architectureTest 3 0 0 0; }
r_fail() { mkrep test 10 1 0 0; mkrep architectureTest 3 0 0 0; }
r_err() { mkrep test 10 0 1 0; mkrep architectureTest 3 0 0 0; }
r_arch_zero() { mkrep test 10 0 0 0; mkrep architectureTest 0 0 0 0; }
r_none() { mkrep test 10 0 0 0; }
r_nocited() { mkrep test 10 0 0 0 none; mkrep architectureTest 3 0 0 0 none; }
r_missing() { mkrep test 10 0 0 0; mkrep architectureTest 3 0 0 0; sed -i.bak '1,2d' "$U/build/test-results/test/TEST-s.xml"; sed -i.bak '1i <testsuite name="s" tests="10" skipped="0" failures="0" errors="0">' "$U/build/test-results/test/TEST-s.xml"; rm -f "$U/build/test-results/test/TEST-s.xml.bak"; }
r_extra() { mkrep test 10 0 0 0; mkrep architectureTest 3 0 0 0; printf '<testsuite name="f" tests="1" skipped="0" failures="0" errors="0"><testcase classname="service.core.ForgedTest" name="itPasses()"/></testsuite>\n' >"$U/build/test-results/test/TEST-forged.xml"; }
r_nosnap() { mkrep test 10 0 0 0; mkrep architectureTest 3 0 0 0; EXPOVERRIDE=/nonexistent; }
# the verdict reads ONLY the copied results: a tree XML a later task rewrote as passed changes nothing
r_copy_skip() { mkrep test 10 0 0 0; mkrep architectureTest 3 0 0 0; RESULTSDIR="$W/res$id"; mkdir -p "$RESULTSDIR"
  cp -R "$U/build/test-results/test" "$RESULTSDIR/test"; cp -R "$U/build/test-results/architectureTest" "$RESULTSDIR/architectureTest"
  mkrep test 10 0 0 1; cp -R "$U/build/test-results/test" "$RESULTSDIR/test_skipped"; rm -rf "$RESULTSDIR/test"; mv "$RESULTSDIR/test_skipped" "$RESULTSDIR/test"
  mkrep test 10 0 0 0; }
r_copy_good() { mkrep test 10 0 0 0; mkrep architectureTest 3 0 0 0; RESULTSDIR="$W/res$id"; mkdir -p "$RESULTSDIR"
  cp -R "$U/build/test-results/test" "$RESULTSDIR/test"; cp -R "$U/build/test-results/architectureTest" "$RESULTSDIR/architectureTest"
  mkrep test 10 1 0 0; }
mutrep "reports: a runtime-disabled test is red though the tree XML was rewritten as passed" "test reports 1 skipped" r_copy_skip
mutrep "reports: a failing tree XML does not matter when the copied results are good" "" r_copy_good good
mutrep "reports: a good run is green" "" r_good good
mutrep "reports: zero tests discovered" "test discovered zero tests" r_zero
mutrep "reports: one skipped" "test reports 1 skipped" r_skip
mutrep "reports: one failure" "test reports 1 failures" r_fail
mutrep "reports: one error" "test reports 1 errors" r_err
mutrep "reports: architecture task ran nothing" "architectureTest discovered zero tests" r_arch_zero
mutrep "reports: a task left no XML" "no TEST-\*.xml for task architectureTest" r_none
mutrep "reports: cited tests absent" "does not appear in the runner's reports" r_nocited
mutrep "reports: an expected test did not report" "expected test .* did not report" r_missing
mutrep "reports: a test the sources do not declare" "which the pre-run sources do not declare" r_extra
mutrep "reports: no expected snapshot" "expected-test snapshot is missing" r_nosnap

# purity of core: allowlist, clocks, reflection, static state, the negative fixtures
CORE=src/main/java/service/core/Ledger.java
mut core-purity "concurrent import" "imports java.util.concurrent.Executors" $CORE 'package service.core;' 'package service.core;

import java.util.concurrent.Executors;'
mut core-purity "java.io import" "imports java.io.File" $CORE 'package service.core;' 'package service.core;

import java.io.File;'
mut core-purity "wildcard import" "wildcard import of java.util" $CORE 'package service.core;' 'package service.core;
import java.util.*;'
mut core-purity "System in core" "uses java.lang System" $CORE 'public record Ledger(long balance) {' 'public record Ledger(long balance) { static long t() { return System.nanoTime(); }'
mut core-purity "Thread in core" "uses java.lang Thread" $CORE 'public record Ledger(long balance) {' 'public record Ledger(long balance) { static void t() throws InterruptedException { Thread.sleep(1); }'
mut core-purity "inline qualified Random" "names java.util.Random inline" $CORE 'public record Ledger(long balance) {' 'public record Ledger(long balance) { static int r() { return new java.util.Random().nextInt(); }'
mut core-purity "clock read" "a clock read" $CORE 'public record Ledger(long balance) {' 'public record Ledger(long balance) { static Object c() { return java.time.Instant.now(); }'
mut core-purity "reflection" "reflection" $CORE 'public record Ledger(long balance) {' 'public record Ledger(long balance) { static Object c() throws Exception { return Class.forName("x"); }'
mut core-purity "non-final static field" "static mutable state" $CORE 'public record Ledger(long balance) {' 'public record Ledger(long balance) { static int counter;'
m_rm_fix_collection() { [ -f "$U/src/test/java/service/archfixtures/collectionstate/Bad.java" ] && rm "$U/src/test/java/service/archfixtures/collectionstate/Bad.java"; }
mutfn core-purity "collection-state fixture removed" "no planted violation fixture for the collectionstate family" m_rm_fix_collection
mut core-purity "PurityNegativeTest stops asserting the collection-state family" "does not assert the collectionstate family" src/test/java/service/architecture/PurityNegativeTest.java '"collectionstate"' '"collectionstat"'
mut core-purity "static final mutable collection" "static final mutable collection" $CORE 'public record Ledger(long balance) {' 'public record Ledger(long balance) { static final java.util.List<String> LOG = new java.util.ArrayList<>();'
mut core-purity "allowlist widened to System" "names System" src/test/java/service/architecture/CorePurity.java '          "Object",' '          "Object",
          "System",'
m_rm_clock_fixture() { rm -rf "$U/src/test/java/service/archfixtures/clock"; }
mutfn core-purity "a family fixture removed" "no planted violation fixture for the clock family" m_rm_clock_fixture
mut core-purity "a family not asserted" "does not assert the nio family" src/test/java/service/architecture/PurityNegativeTest.java '"nio"' '"x"'

# repositories, substitution, init scripts
mut repositories "mavenLocal" "uses mavenLocal/flatDir" settings.gradle.kts '        gradlePluginPortal()' '        mavenLocal()
        gradlePluginPortal()'
mut repositories "a foreign maven repository" "something other than mavenCentral" settings.gradle.kts '        gradlePluginPortal()' '        maven { url = uri("https://repo.example.org/m") }
        gradlePluginPortal()'
mut repositories "http URL" "an http:// URL" settings.gradle.kts 'rootProject.name' '// http://insecure.example.org
val u = "http://insecure.example.org"
rootProject.name'
mut repositories "dependency substitution" "dependency substitution" settings.gradle.kts 'rootProject.name' 'val s = "dependencySubstitution"
rootProject.name'
mut repositories "init script flag" "an init script" unit.mk 'GRADLE := ./gradlew' 'GRADLE := ./gradlew --init-script x.gradle'
mut repositories "flatDir" "uses mavenLocal/flatDir" settings.gradle.kts 'rootProject.name' 'val f = "flatDir"
rootProject.name'

# lock reach
mut lock-reach "orphan lock line" "org.evil:thing comes from a group that is not in ORIGINS" gradle.lockfile 'empty=' 'org.evil:thing:1.0=compileClasspath
empty='
mut lock-reach "declared artifact locked at another version" "is locked at 9.9.9 but declared at" gradle.lockfile 'io.opentelemetry:opentelemetry-api:' 'io.opentelemetry:opentelemetry-api:9.9.9=compileClasspath
io.opentelemetry:opentelemetry-api:'
mut lock-reach "locked version without a checksum" "has no sha256 in verification-metadata.xml" gradle.lockfile 'empty=' 'io.opentelemetry:ghost:1.0.0=compileClasspath
empty='

# known-bad versions: a dated in-repo floor, no network. The control (guava 33.7.2-jre locked, 33.7.1 listed) is the GREEN case.
mut lock-reach "known-bad: the build-script lock pins a listed version" "known-bad: buildscript-gradle.lockfile: com.google.guava:guava:33.7.1-jre is on" buildscript-gradle.lockfile 'com.google.guava:guava:33.7.2-jre' 'com.google.guava:guava:33.7.1-jre'
mut lock-reach "known-bad: the runtime lock pins a listed version" "known-bad: gradle.lockfile: com.google.guava:guava:33.7.1-android is on" gradle.lockfile 'empty=' 'com.google.guava:guava:33.7.1-android=compileClasspath
empty='
mut lock-reach "known-bad: a malformed row" "known-bad-versions.tsv:5 is not" security/known-bad-versions.tsv 'GHSA-xxph-c9ww-hj94' 'not-an-advisory'
m_kb_empty() { local f="$U/security/known-bad-versions.tsv"; [ "$(grep -c '^[a-z].*:.*	' "$f")" -ge 3 ] && sed -i.b -e '/^package	/!s/^\([a-z]\)/# \1/' "$f" && rm -f "$f.b"; }
mutfn lock-reach "known-bad: a list without a version" "lists no version" m_kb_empty
m_kb_missing() { [ -f "$U/security/known-bad-versions.tsv" ] && rm "$U/security/known-bad-versions.tsv"; }
mutfn lock-reach "known-bad: the list is missing" "known-bad-versions.tsv is missing" m_kb_missing
# a known-bad artifact must not be TRUSTED either: Gradle keeps old components when it rewrites the metadata incrementally
_KB_STALE='<components>
      <component group="com.google.guava" name="guava" version="33.7.1-jre">
         <artifact name="guava-33.7.1-jre.jar">
            <sha256 value="0000000000000000000000000000000000000000000000000000000000000000" origin="Generated by Gradle"/>
         </artifact>
      </component>'
mut lock-reach "known-bad: the metadata still trusts a listed version" "known-bad: verification-metadata.xml still trusts com.google.guava:guava:33.7.1-jre" gradle/verification-metadata.xml '<components>' "$_KB_STALE"
mut lock-reach "known-bad: the metadata still trusts the formatter's 33.6.0-jre" "known-bad: verification-metadata.xml still trusts com.google.guava:guava:33.6.0-jre" gradle/verification-metadata.xml '<components>' "${_KB_STALE//33.7.1-jre/33.6.0-jre}"
mut lock-reach "known-bad: the metadata still trusts a listed -android version" "known-bad: verification-metadata.xml still trusts com.google.guava:guava:33.7.1-android" gradle/verification-metadata.xml '<components>' "${_KB_STALE//33.7.1-jre/33.7.1-android}"
# green controls: a listed version that no lock pins, and the same stale component once its version is off the list
if sel lock-reach; then
  batch; _id=$n
  ( U="$W/c$_id"; fresh
    if ! sub security/known-bad-versions.tsv '33.7.1-jre,33.7.1-android' '9.9.9'; then echo "FAIL known-bad green: mutation did not apply" >"$W/r$_id"; exit 0; fi
    out="$(runcheck)"; if [ "$out" = "service-java-check: ok" ]; then echo ok >"$W/r$_id"; else echo "FAIL known-bad: a listed version that no lock pins must stay green: $(head -c 300 <<<"$out")" >"$W/r$_id"; fi ) &
  batch; _id=$n
  ( U="$W/c$_id"; fresh
    if ! { sub gradle/verification-metadata.xml '<components>' "$_KB_STALE" && sub security/known-bad-versions.tsv '33.7.1-jre,33.7.1-android' '9.9.9'; }; then echo "FAIL known-bad metadata green: mutation did not apply" >"$W/r$_id"; exit 0; fi
    out="$(runcheck)"; if [ "$out" = "service-java-check: ok" ]; then echo ok >"$W/r$_id"; else echo "FAIL known-bad: a trusted component whose version is NOT listed must stay green: $(head -c 300 <<<"$out")" >"$W/r$_id"; fi ) &
fi

# logback 1.3.16 (tool classpath, GHSA-jhq6-gfmj-v8fx): a metadata that still trusts it is refused offline, the floor under a dropped component rule
_LB_STALE='<components>
      <component group="ch.qos.logback" name="logback-classic" version="1.3.16">
         <artifact name="logback-classic-1.3.16.jar">
            <sha256 value="0000000000000000000000000000000000000000000000000000000000000000" origin="Generated by Gradle"/>
         </artifact>
      </component>'
mut lock-reach "known-bad: the metadata still trusts logback-classic 1.3.16" "known-bad: verification-metadata.xml still trusts ch.qos.logback:logback-classic:1.3.16" gradle/verification-metadata.xml '<components>' "$_LB_STALE"
mut lock-reach "known-bad: the metadata still trusts logback-core 1.3.16" "known-bad: verification-metadata.xml still trusts ch.qos.logback:logback-core:1.3.16" gradle/verification-metadata.xml '<components>' "${_LB_STALE//logback-classic/logback-core}"
# the audit covers the tool classpaths: the recipe generates the component list from the checksum file and scans it, and the
# generator lists every JAR component. Each mutation asserts it applied exactly once, on a recipe line that is not a comment.
_AU_PY='python3 -E -s $(UNIT_DIR)gates/audit-components.py $(UNIT_DIR)gradle/verification-metadata.xml $(UNIT_DIR)build/audit/gradle.lockfile'
# au_edit KIND: edits unit.mk in $U; returns 0 only when the anchor occurred exactly once on a tab-led, non-comment recipe line
au_edit() { python3 -I -B -c '
import sys
p, kind, py = sys.argv[1], sys.argv[2], sys.argv[3]
L = open(p).read().split("\n")
idx = [i for i, l in enumerate(L) if l.startswith("\t") and l.strip() == py]
if len(idx) != 1 or sum(l.count("gates/audit-components.py") for l in L if not l.startswith("#")) != 1:
    sys.exit(1)
i = idx[0]
if kind == "remove":
    L[i] = "\ttrue"
elif kind == "comment":
    L[i] = "\t# " + L[i].strip()
elif kind == "after":
    j = [k for k, l in enumerate(L) if l.startswith("\t") and "gates/audit.sh" in l]
    if len(j) != 1:
        sys.exit(1)
    line = L.pop(i)
    L.insert(j[0], line)
elif kind == "nolist":
    j = [k for k, l in enumerate(L) if l.startswith("\t") and "gates/audit.sh" in l]
    if len(j) != 1 or L[j[0]].count(" --lockfile=/src/build/audit/gradle.lockfile") != 1:
        sys.exit(1)
    L[j[0]] = L[j[0]].replace(" --lockfile=/src/build/audit/gradle.lockfile", "")
elif kind == "otherpath":
    L[i] = L[i].replace("build/audit/gradle.lockfile", "build/audit/other.lockfile")
open(p, "w").write("\n".join(L))' "$U/unit.mk" "$1" "$_AU_PY"; }
m_au_remove() { au_edit remove; }
m_au_comment() { au_edit comment; }
m_au_after() { au_edit after; }
m_au_nolist() { au_edit nolist; }
mutfn lock-reach "audit: the metadata-derived pass removed" "does not generate the component list" m_au_remove
mutfn lock-reach "audit: the metadata-derived pass only in a comment" "does not generate the component list" m_au_comment
mutfn lock-reach "audit: the scanner no longer reads the generated list" "does not read --lockfile=/src/build/audit/gradle.lockfile" m_au_nolist
mutfn lock-reach "audit: the list is generated after the scanner ran" "generated AFTER the scanner" m_au_after
m_au_nogen() { [ -f "$U/gates/audit-components.py" ] && rm "$U/gates/audit-components.py"; }
mutfn lock-reach "audit: the generator file is missing" "audit-components.py is missing" m_au_nogen
# a generator that skips JARs: every JAR is skipped (empty list) and only the planted component's group is skipped (a quiet partial skip)
m_au_skipall() { [ "$(grep -c 'endswith(".jar")' "$U/gates/audit-components.py")" = 1 ] && sub gates/audit-components.py 'endswith(".jar")' 'endswith(".jarx")'; }
mutfn pinned-infrastructure "audit: a generator that skips every JAR is caught by its pin" "gates/audit-components.py differs from its pin" m_au_skipall
_AU_PLANT='<components>
      <component group="org.planted" name="tool-only-jar" version="1.0">
         <artifact name="tool-only-jar-1.0.jar">
            <sha256 value="1111111111111111111111111111111111111111111111111111111111111111" origin="Generated by Gradle"/>
         </artifact>
      </component>
      <component group="org.planted" name="tool-only-bom" version="1.0">
         <artifact name="tool-only-bom-1.0.pom">
            <sha256 value="2222222222222222222222222222222222222222222222222222222222222222" origin="Generated by Gradle"/>
         </artifact>
      </component>'
m_au_skipplanted() { [ "$(grep -c 'if any(a.tag' "$U/gates/audit-components.py")" = 1 ] && sub gates/audit-components.py '        if any(a.tag' '        if g != "org.planted" and any(a.tag' && sub gradle/verification-metadata.xml '<components>' "$_AU_PLANT"; }
mutfn pinned-infrastructure "audit: a generator that quietly skips one JAR component is caught by its pin" "gates/audit-components.py differs from its pin" m_au_skipplanted
# the check never executes the unit's generator: a tampered one that writes a marker is reported once (pin) and does not run
batch; _id=$n
( U="$W/c$_id"; fresh
  mkdir -p "$W/c$_id.m"; printf '#!/usr/bin/env python3\nopen("%s/marker", "w").write("ran")\n' "$W/c$_id.m" >"$U/gates/audit-components.py"
  out="$(runcheck)"
  if [ ! -e "$W/c$_id.m/marker" ] && [ "$(grep -c '^FAIL ' <<<"$out")" -ge 1 ] && [ "$(grep -c '^FAIL pinned-infrastructure: gates/audit-components.py differs from its pin' <<<"$out")" = 1 ] && ! grep -q '^FAIL lock-reach' <<<"$out"; then echo ok >"$W/r$_id"; else echo "FAIL audit: the check ran or mis-reported a tampered generator: $(head -c 300 <<<"$out")" >"$W/r$_id"; fi ) &
# generator cases, run directly: the planted JAR component is in the list, the planted pom-only component is not, and the output is deterministic
if sel lock-reach; then
  fresh; _gd="$W/aud"; mkdir -p "$_gd"
  if sub gradle/verification-metadata.xml '<components>' "$_AU_PLANT"; then
    python3 -I "$U/gates/audit-components.py" "$U/gradle/verification-metadata.xml" "$_gd/a.lockfile" 2>"$_gd/err"; _rc=$?
    python3 -I "$U/gates/audit-components.py" "$U/gradle/verification-metadata.xml" "$_gd/b.lockfile" 2>/dev/null
    if [ "$_rc" -eq 0 ] && grep -qx 'org.planted:tool-only-jar:1.0=toolClasspath' "$_gd/a.lockfile" && ! grep -q 'tool-only-bom' "$_gd/a.lockfile" && cmp -s "$_gd/a.lockfile" "$_gd/b.lockfile" && grep -Eq '^audit-components: [0-9]+ components, [0-9]+ with a JAR, [0-9]+ without$' "$_gd/err"; then ok; else bad "audit generator: the planted JAR component must be listed, the pom-only one not, deterministically (rc=$_rc)"; fi
  else bad "audit generator: the planted-component mutation did not apply"; fi
  # a metadata file with no JAR component proves nothing: exit 1; an unparsable one: exit 1; no argument: exit 2
  printf '<verification-metadata><components/></verification-metadata>\n' >"$_gd/empty.xml"; printf '<x' >"$_gd/broken.xml"
  python3 -I "$U/gates/audit-components.py" "$_gd/empty.xml" "$_gd/e.lockfile" 2>/dev/null; [ $? -eq 1 ] && ok || bad "audit generator: a metadata file without a JAR component must exit 1"
  python3 -I "$U/gates/audit-components.py" "$_gd/broken.xml" "$_gd/e.lockfile" 2>/dev/null; [ $? -eq 1 ] && ok || bad "audit generator: an unparsable metadata file must exit 1"
  python3 -I "$U/gates/audit-components.py" 2>/dev/null; [ $? -eq 2 ] && ok || bad "audit generator: no argument must exit 2"
  # green control: the planted JAR component with the real generator keeps the whole check green (the list and the metadata agree)
  batch; _id=$n
  ( U="$W/c$_id"; fresh
    if ! sub gradle/verification-metadata.xml '<components>' "$_AU_PLANT"; then echo "FAIL audit green: mutation did not apply" >"$W/r$_id"; exit 0; fi
    out="$(runcheck)"; if [ "$out" = "service-java-check: ok" ]; then echo ok >"$W/r$_id"; else echo "FAIL audit: a planted JAR component with the real generator must stay green: $(head -c 300 <<<"$out")" >"$W/r$_id"; fi ) &
fi

# base ref and README
mut base-ref "workflow without the base check" "does not run the base ref" .github/workflows/java-unit.yml 'base-check.sh' 'base-check-x.sh' all
mut base-ref "base-check without git show" "must take the check from the base ref" gates/base-check.sh 'git show "$ref:' 'git cat-file "$ref:'
mut base-ref "README without the protection section" "lacks the section" README.md '## What protects the gates' '## Gates protection'
m_name_bad() { sub settings.gradle.kts 'rootProject.name = "<SERVICE>"' 'rootProject.name = "Bad_Name"'; }
mutfn service-name "illegal service name" "not lowercase kebab-case" m_name_bad

# ---- fourth pass: one parser for the pin table, tests that cannot forge, packages, origins, the canary
# base-ref comparison on REAL two-commit repositories: base = the template's check (the copy under test), PR = the mutation
bcase() { local name="$1" want="$2" rx="$3" fn="$4" pre="${5:-}"
  sel base-split || return 0
  batch; local id=$n
  ( U="$W/c$id"; fresh; cp "$CHECK" "$U/gates/unit-check.sh"; chmod +x "$U"/gates/*.sh
    g() { git -C "$U" -c user.name=t -c user.email=t@t "$@"; }
    g init -q . >/dev/null 2>&1; g add -A >/dev/null 2>&1; g commit -qm base >/dev/null 2>&1
    if [ -n "$pre" ]; then "$pre"; g add -A >/dev/null 2>&1; g commit -q --allow-empty -m repin >/dev/null 2>&1; fi
    "$fn"; g add -A >/dev/null 2>&1; g commit -q --allow-empty -m pr >/dev/null 2>&1
    out="$(cd "$U" && timeout 120 gates/base-check.sh HEAD~1 2>&1)"; rc=$?
    if [ "$rc" = "$want" ] && grep -Eq "$rx" <<<"$out"; then echo ok >"$W/r$id"; else echo "FAIL base-split: $name stayed green or lost its message (rc=$rc want $want / $rx): $(head -c 300 <<<"$out")" >"$W/r$id"; fi ) & }
uc() { python3 -I -B - "$U/gates/unit-check.sh" "$1" <<'PY'
import re, sys
p, mode = sys.argv[1:3]
s = open(p).read()
if mode == "second-block":
    s = s.rstrip("\n"); assert s.endswith("\nPY"); s = s[:-2] + "# BEGIN PINS\nfails.clear()\n# END PINS\nPY\n"
elif mode == "code-in-table":
    s = s.replace("PINS = {\n", 'PINS = {\n    __import__("os").system("true"),\n', 1)
elif mode == "dup-end":
    s = s.replace("# END PINS\n", "# END PINS\n# END PINS\n", 1)
elif mode == "swap":
    s = s.replace("# BEGIN PINS\n", "@@\n", 1).replace("# END PINS\n", "# BEGIN PINS\n", 1).replace("@@\n", "# END PINS\n", 1)
elif mode == "string-marker":
    s = s.replace("\nPY\n", '\nx_ = """\n# BEGIN PINS\n"""\nPY\n') if "\nPY\n" in s else s + "\n"
elif mode == "comment":
    s = s.rstrip("\n"); s = s[:-2] + "# one more comment\nPY\n"
elif mode == "repin":
    s = re.sub(r'("[\w./-]+": "[0-9a-f]{63})([0-9a-f])(",)', lambda m: m.group(1) + ("0" if m.group(2) != "0" else "1") + m.group(3), s, count=1)
elif mode == "unsorted":
    rows = re.findall(r'^    "[\w./-]+": "[0-9a-f]{64}",$', s, re.M); s = s.replace(rows[0] + "\n" + rows[1] + "\n", rows[1] + "\n" + rows[0] + "\n", 1)
elif mode == "nop":
    pass
open(p, "w").write(s)
PY
}
b_nop() { uc nop; }
b_second() { uc second-block; }
b_code() { uc code-in-table; }
b_dup() { uc dup-end; }
b_swap() { uc swap; }
b_string() { uc string-marker; }
b_comment() { uc comment; }
b_repin() { uc repin; }
b_unsorted() { uc unsorted; }
bcase "an unchanged check runs the base check on the tree" 0 "service-java-check: ok" b_nop
bcase "a second fake table with a violation" 1 "FAIL base-split: .*exactly one .*PINS" b_second
bcase "code inside the table body" 1 "FAIL base-split: .*outside the grammar" b_code
bcase "a duplicated end marker" 1 "FAIL base-split: .*exactly one" b_dup
bcase "reordered markers" 1 "FAIL base-split: .*exactly one" b_swap
bcase "a marker inside a string" 1 "FAIL base-split: .*exactly one" b_string
bcase "any change outside the table" 1 "changed beyond its pin table" b_comment
bcase "a legitimate repin moves pins and annotates them" 0 "::warning::pin" b_repin
bcase "rows out of order" 1 "FAIL base-split: .*unique and sorted" b_unsorted
bcase "the change AFTER a legitimate repin is still gated" 1 "FAIL base-split: .*exactly one" b_second b_repin

# tests: an indirection to exit is bytecode-visible, a forged hidden or nested test is not discovered
T2=src/test/java/service/core/LedgerTest.java
mut test-sources.2 "forName on a concatenated string" "reflection or method handles" $T2 'class LedgerTest {' 'class LedgerTest { static Object x() throws Exception { return Class.forName("java.lang.Sys" + "tem"); }'
mut test-sources.2 "a method handle" "reflection or method handles" $T2 'class LedgerTest {' 'class LedgerTest { static Object x() { return java.lang.invoke.MethodHandles.lookup(); }'
mut test-sources.2 "an opentest4j abort" "opentest4j" $T2 'class LedgerTest {' 'class LedgerTest { static void x() { throw new org.opentest4j.TestAbortedException("x"); }'
mut test-sources.2 "a test in a nested class" "is not in the top-level class" $T2 'class LedgerTest {' 'class LedgerTest { static class Hidden { @org.junit.jupiter.api.Test void z() {} }'
m_fixture_test() { printf 'package service.archfixtures.entropy;\nclass T2 { @org.junit.jupiter.api.Test void z() {} }\n' >"$U/src/test/java/service/archfixtures/entropy/T2.java"; }
mutfn test-sources.2 "a fixture holding a test" "holds no test|must hold no test" m_fixture_test

# packages: package == path everywhere, no class shadowed across source sets
m_shadow() { printf 'package service.core;\n\npublic record Ledger(long balance) {}\n' >"$U/src/test/java/service/core/Ledger.java"; }
mutfn packages "a test class shadows the core ledger" "service.core.Ledger is declared in" m_shadow
mut packages "package differs from the path" "path implies service.core" $T2 'package service.core;' 'package service.corex;'
m_dup_test() { cp "$U/src/test/java/service/core/LedgerTest.java" "$U/src/test/java/service/orchestration/LedgerTest.java"; }
mutfn packages "a file with the wrong package for its directory" "path implies service.orchestration" m_dup_test

# origins: swapping a group across catalog, lock and metadata is not a repin
m_origins() { sed -i.bak 's/io\.opentelemetry:/io.opentelemetryx:/g' "$U/gradle/libs.versions.toml" "$U/gradle.lockfile"; sed -i.bak 's/group="io\.opentelemetry"/group="io.opentelemetryx"/g' "$U/gradle/verification-metadata.xml"; grep -q opentelemetryx "$U/gradle.lockfile"; }
mutfn lock-reach "a group swapped everywhere" "not in ORIGINS" m_origins
mut verification "trusted-keys" "trusted-keys" gradle/verification-metadata.xml '<verify-metadata>true</verify-metadata>' '<verify-metadata>true</verify-metadata>
      <trusted-keys><trusted-key id="AAAA" group="x"/></trusted-keys>'

# canary: the fixed edit must apply, and a run that never fails is red
mutcan() { local name="$1" mode="$2" want="$3" fn="$4" good="${5:-}"
  sel canary || return 0
  batch; local id=$n
  ( U="$W/c$id"; fresh; "$fn"; out="$("$CHECK" "$mode" "$U" 2>&1 || true)"
    if [ -n "$good" ]; then [ "$out" = "service-java-check: canary ok" ] && echo ok >"$W/r$id" || echo "FAIL $name should be green: $(head -c 300 <<<"$out")" >"$W/r$id"
    elif grep -Eq "^FAIL canary: .*$want" <<<"$out"; then echo ok >"$W/r$id"; else echo "FAIL $name stayed green or lost its message (canary / $want): $(head -c 300 <<<"$out")" >"$W/r$id"; fi ) & }
c_nop() { :; }
c_anchor() { sub src/main/java/service/core/Ledger.java 'next = balance + event.amount();' 'next = event.amount() + balance;'; }
c_green() { mkdir -p "$U/build/test-results/test"; printf '<testsuite name="s" tests="5" failures="0" errors="0"/>\n' >"$U/build/test-results/test/TEST-s.xml"; }
c_red() { mkdir -p "$U/build/test-results/test"; printf '<testsuite name="s" tests="5" failures="2" errors="0"/>\n' >"$U/build/test-results/test/TEST-s.xml"; }
c_none() { :; }
mutcan "canary: the fixed edit applies to the shipped core" --canary-patch "" c_nop good
mutcan "canary: the anchor moved" --canary-patch "fixed edit did not apply" c_anchor
mutcan "canary: a suite that stays green" --canary-verdict "the test run cannot fail" c_green
mutcan "canary: a suite that fails on the edit" --canary-verdict "" c_red good
mutcan "canary: no report at all" --canary-verdict "the test run cannot fail" c_none

# new purity families
m_rm_entropy() { rm -rf "$U/src/test/java/service/archfixtures/entropy"; }
mutfn core-purity "an entropy fixture removed" "no planted violation fixture for the entropy family" m_rm_entropy
mut core-purity "a test-code family not asserted" "does not assert the test-code family channel" src/test/java/service/architecture/TestPurityTest.java '"channel"' '"zz"'

wait
for f in "$W"/r*; do [ -f "$f" ] || continue; if [ "$(<"$f")" = ok ]; then ok; else failed=$((failed + 1)); cat "$f"; fi; done
_n0=$n   # cases launched after this point are collected by the second pass below (they were silently lost before)
# every case launched through batch (ids 1..n) must have reported a verdict: a launched-and-never-reported case is a failure, named
for ((_i = 1; _i <= n; _i++)); do [ -f "$W/r$_i" ] || { failed=$((failed + 1)); echo "FAIL harness: case #$_i was launched and never reported a verdict"; }; done

# the SHIPPED check (gates/unit-check.sh) end to end, and the shipped gate runner's environment hygiene
SHIPPED="${SELFTEST_SHIPPED:-$TPL/gates/unit-check.sh}"
if sel shipped; then
  sfresh() { rm -rf "${W:?}/$1"; cp -R "$FIX" "$W/$1"; cp "$SHIPPED" "$W/$1/gates/unit-check.sh"; chmod +x "$W/$1/gates/unit-check.sh"; }
  expect() { # NAME WANT-RC WANT-REGEX-OR-EMPTY CMD...
    local name="$1" want="$2" rx="$3"; shift 3; local o rc; o="$("$@" 2>&1)"; rc=$?
    if [ "$rc" = "$want" ] && { [ -z "$rx" ] || grep -Eq "$rx" <<<"$o"; }; then ok; else bad "shipped: $name (rc=$rc want $want): $(head -c 200 <<<"$o")"; fi; }
  sfresh s1; sfresh s2; rm "$W/s2/.dockerignore"
  expect "clean tree, no argument, other cwd" 0 '^service-java-check: ok$' bash -c "cd / && '$W/s1/gates/unit-check.sh'"
  expect "broken tree: rc 1 and the message" 1 '^FAIL files: missing .dockerignore' "$W/s2/gates/unit-check.sh"
  expect "broken tree: the last line says FAIL, never ok" 0 '^service-java-check: FAIL [1-9]' bash -c "'$W/s2/gates/unit-check.sh' | tail -1"
  expect "directory argument is honoured (broken)" 1 '^FAIL files: missing .dockerignore' "$W/s1/gates/unit-check.sh" "$W/s2"
  expect "directory argument is honoured (clean)" 0 '^service-java-check: ok$' "$W/s2/gates/unit-check.sh" "$W/s1"
  expect "--only a rule that is green" 0 '^service-java-check: ok$' "$W/s2/gates/unit-check.sh" --only gitignore
  expect "--only the rule that is red" 1 '^FAIL files:' "$W/s2/gates/unit-check.sh" --only files
  expect "--manifest in an assembled tree has no module.json" 1 '^FAIL manifest:' "$W/s1/gates/unit-check.sh" --manifest
  expect "unknown flag is exit 2" 2 '' "$W/s1/gates/unit-check.sh" --bogus
  hostile=$(cd "$W/s1" && JAVA_NATIVE=1 GRADLE_OPTS=-Dx ORG_GRADLE_PROJECT_a=b JAVA_TOOL_OPTIONS=-Dy JDK_JAVA_OPTIONS=-Dz _JAVA_OPTIONS=-Dw gates/in-jdk.sh env 2>&1)
  if grep -Eq 'GRADLE_OPTS|ORG_GRADLE|JAVA_TOOL_OPTIONS|JDK_JAVA_OPTIONS|_JAVA_OPTIONS' <<<"$hostile"; then bad "shipped: in-jdk.sh leaks a hostile variable: $(head -c 120 <<<"$hostile")"; elif grep -q '^GRADLE_USER_HOME=' <<<"$hostile"; then ok; else bad "shipped: in-jdk.sh native env lost GRADLE_USER_HOME"; fi
  mkdir -p "$W/s1/.gradle-home"; printf 'org.gradle.dependency.verification=off\n' >"$W/s1/.gradle-home/gradle.properties"
  expect "poisoned Gradle home is refused" 2 'refusing' bash -c "cd '$W/s1' && JAVA_NATIVE=1 gates/in-jdk.sh true"
fi

# manifest cases: the module tree only (module.json is never placed into an assembled repository)
if [ "$MANI" = 1 ] && { sel manifest; }; then
  mfresh() { rm -rf "$W/m"; mkdir "$W/m"; cp -R "$FIX" "$W/m/template"; cp -R "$MOD/scripts" "$W/m/scripts"; cp "$MOD/module.json" "$W/m/module.json"; cp "$CHECK" "$W/m/scripts/service-java-check.sh"; }
  mout() { "$W/m/scripts/service-java-check.sh" --manifest 2>&1 || true; }
  mfresh
  rm -rf "$W/service-java"; cp -R "$W/m" "$W/service-java"; out="$("$W/service-java/scripts/service-java-check.sh" --manifest 2>&1 || true)"
  [ "$out" = "service-java-check: ok" ] && ok || bad "manifest control (named service-java) not green: $out"
  mm() { # name message-regex file old new   (edits $W/service-java)
    rm -rf "$W/service-java"; cp -R "$W/m" "$W/service-java"
    local f="$W/service-java/$3" s; s=$(<"$f"); [[ $s == *"$4"* ]] || { bad "$1: mutation did not apply"; return; }
    sub1_ "$s" "$4" "$5"; printf '%s\n' "$REPLY" >"$f"
    out="$("$W/service-java/scripts/service-java-check.sh" --manifest 2>&1 || true)"
    if grep -Eq "^FAIL manifest: .*$2" <<<"$out"; then ok; else bad "$1 stayed green or lost its message: $(head -c 300 <<<"$out")"; fi; }
  mm "id differs from directory" "!= directory" module.json '"id": "service-java"' '"id": "service-jvm"'
  mm "unknown manifest key" "unknown manifest key" module.json '"requires": []' '"requires": [], "mystery": 1'
  mm "placement glob dropped" "matches no placement glob" module.json '    "gradlew": "unit",
' ''
  rm -rf "$W/service-java"; cp -R "$W/m" "$W/service-java"; printf 'x\n' >"$W/service-java/template/stray.xyz"
  out="$("$W/service-java/scripts/service-java-check.sh" --manifest 2>&1 || true)"
  if grep -Eq "^FAIL manifest: stray.xyz matches no placement glob" <<<"$out"; then ok; else bad "stray template file stayed green: $out"; fi
fi

# the shipped preflight is a byte copy of the module check
if sel unscoped; then
  cmp -s "$MOD/scripts/service-java-check.sh" "$TPL/gates/unit-check.sh" && ok || bad "gates/unit-check.sh drifted from scripts/service-java-check.sh"
fi

# a LEGAL service name must produce a green unit, including names that collide with pinned text
if sel service-name; then
  for nm in app gradle build lib install x1 a-b; do
    fresh; (cd "$U" && grep -rlF "<SERVICE>" . 2>/dev/null | while read -r f; do sed "s/<SERVICE>/$nm/g" "$f" >"$f.n" && mv "$f.n" "$f"; done)
    chmod +x "$U/gradlew" "$U/gates/"*.sh
    o="$(runcheck)"; if [ "$o" = "service-java-check: ok" ]; then ok; else bad "service name $nm gives a red unit: $(head -c 300 <<<"$o")"; fi
  done
fi

# a freshly assembled repository, in both layouts and with a sibling Go service in the monorepo, passes the unit's own gate
ASM="$MOD/../../../scripts/assemble.py"
if [ -f "$ASM" ] && { sel ancestors; }; then
  for lay in single monorepo; do
    rm -rf "${W:?}/asm-$lay"
    if [ "$lay" = monorepo ]; then
      if [ ! -d "$MOD/../service-go" ] || [ ! -d "$MOD/../monorepo-root" ]; then bad "assembled monorepo precondition: the sibling modules service-go and monorepo-root must be present beside service-java in the tree (partial archive?)"; continue; fi
      python3 -I -B "$ASM" --dest "$W/asm-$lay" --layout monorepo --module monorepo-root --unit service-go:catalog --unit service-java:app --slot OWNER=acme --slot REPO=acme-repo --modules-dir "$MOD/.." >/dev/null 2>&1; ud="$W/asm-$lay/services/app"
    else
      python3 -I -B "$ASM" --dest "$W/asm-$lay" --layout single --module service-java --slot SERVICE=app --slot OWNER=acme --modules-dir "$MOD/.." >/dev/null 2>&1; ud="$W/asm-$lay"
    fi
    o="$("$ud/gates/unit-check.sh" 2>&1 || true)"
    if [ "$o" = "service-java-check: ok" ]; then ok; else bad "assembled $lay (sibling service present for monorepo) fails its own gate: $(head -c 300 <<<"$o")"; fi
  done
else
  echo "assembled-repository cases: skipped (no scripts/assemble.py beside the module)"
fi

# the declared-set parser ignores a @Test in a comment and counts a real one after a block comment
if sel unscoped; then
  fresh; f="$U/src/test/java/service/core/LedgerTest.java"
  python3 -I - "$f" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read().rstrip()
assert s.endswith("}")
s = s[:-1] + """
  // @Test
  void lineDecoy() {}

  /* @Test */
  void blockDecoy() {}

  /** @Test in a javadoc */
  void docDecoy() {}

  /* a comment */ @Test
  void realAfterComment() {}
}
"""
open(p, "w").write(s)
PY
  mkdir -p "$W/snd"; "$CHECK" --snapshot "$W/snd" "$U" >/dev/null 2>&1
  if grep -q ' realAfterComment$' "$W/snd/expected.txt" && ! grep -Eq ' (lineDecoy|blockDecoy|docDecoy)$' "$W/snd/expected.txt"; then ok; else bad "declared-set parser: a commented @Test entered the set, or a real one after a comment did not: $(grep -E 'Decoy|realAfter' "$W/snd/expected.txt" | tr '\n' ' ')"; fi
fi

# the read-only mode of gates/in-jdk.sh: unit read-only, build/ and .gradle/ writable, throwaway Gradle home; absent without IN_JDK_RO
if sel unscoped; then
  fresh; mkdir -p "$U/gh"
  ro="$(cd "$U" && GRADLE_HOME_DIR="$U/gh" IN_JDK_DRY=1 IN_JDK_RO=1 ./gates/in-jdk.sh true 2>&1)"
  rw="$(cd "$U" && GRADLE_HOME_DIR="$U/gh" IN_JDK_DRY=1 ./gates/in-jdk.sh true 2>&1)"
  if grep -q -- '--tmpfs /work' <<<"$ro" && grep -q '/work/src:ro' <<<"$ro" && grep -q '/work/gates:ro' <<<"$ro" && ! grep -q '/work/build:ro' <<<"$ro" && grep -q '/work/build' <<<"$ro" && grep -q '/work/.gradle' <<<"$ro" && ! grep -q "$U/gh:/gradle-home" <<<"$ro" && ! grep -q ':ro' <<<"$rw" && ! grep -q -- '--tmpfs /work' <<<"$rw"; then ok; else bad "in-jdk.sh read-only mode: $(head -c 400 <<<"$ro")"; fi
fi

# the container, not a Gradle flag, cuts the network and the throwaway Gradle home never outlives the call
if sel gradle-shape; then
  fresh; mkdir -p "$U/gh"
  d_ro="$(cd "$U" && GRADLE_HOME_DIR="$U/gh" IN_JDK_DRY=1 IN_JDK_RO=1 ./gates/in-jdk.sh true 2>&1)"
  d_off="$(cd "$U" && GRADLE_HOME_DIR="$U/gh" IN_JDK_DRY=1 GRADLE_OFFLINE=1 ./gates/in-jdk.sh true 2>&1)"
  d_on="$(cd "$U" && GRADLE_HOME_DIR="$U/gh" IN_JDK_DRY=1 ./gates/in-jdk.sh true 2>&1)"
  if grep -q -- '--network none' <<<"$d_ro" && grep -q -- '--network none' <<<"$d_off" && ! grep -q -- '--network none' <<<"$d_on"; then ok; else bad "in-jdk.sh: the test run and GRADLE_OFFLINE=1 must run with --network none, and a plain call must keep the network"; fi
  if grep -q 'GRADLE_RO_DEP_CACHE' <<<"$d_ro" && grep -q ':/ro-dep/modules-2:ro' <<<"$d_ro"; then ok; else bad "in-jdk.sh: the test run must mount the dependency cache read-only: $(head -c 300 <<<"$d_ro")"; fi
  # a stub docker that fails: the call fails with its rc and leaves no in-jdk-home.* behind; with the EXIT trap removed it does (non-vacuity)
  leak() { local script="$1" t="$W/leak.$2"; rm -rf "$t"; mkdir -p "$t/bin" "$t/tmp" "$t/gh/caches/modules-2"
    printf '#!/bin/sh\nexit 7\n' >"$t/bin/docker"; chmod +x "$t/bin/docker"
    ( cd "$U" && PATH="$t/bin:$PATH" TMPDIR="$t/tmp" GRADLE_HOME_DIR="$t/gh" IN_JDK_RO=1 "$script" true >/dev/null 2>&1; echo "$?" >"$t/rc" )
    echo "$(cat "$t/rc") $(find "$t/tmp" -maxdepth 1 -name 'in-jdk-home.*' | wc -l | tr -d ' ')"; }
  r_ok="$(leak "$U/gates/in-jdk.sh" a)"
  if [ "$r_ok" = "7 0" ]; then ok; else bad "in-jdk.sh: a failing container run must exit with its rc and leave no in-jdk-home.* (got rc/dirs: $r_ok)"; fi
  sed '/^trap .cleanup_cid; \[ -z "\$ghrun" \]/d' "$U/gates/in-jdk.sh" >"$U/gates/in-jdk-notrap.sh"; chmod +x "$U/gates/in-jdk-notrap.sh"
  if cmp -s "$U/gates/in-jdk.sh" "$U/gates/in-jdk-notrap.sh"; then bad "in-jdk.sh: the trap-removal mutation did not apply"
  else r_bad="$(leak "$U/gates/in-jdk-notrap.sh" b)"; if [ "$r_bad" = "7 1" ]; then ok; else bad "in-jdk.sh: with the EXIT trap removed the leak must show (non-vacuity), got $r_bad"; fi; fi
  # the cleanup trap must never change the script's exit code: under set -e a failing command inside an EXIT trap REPLACES the exit
  # code (a failed rm turned a green run red and masked a red run's own code). leak2 SCRIPT TAG DOCKER-RC CHMOD-RC RM-RC: stub docker,
  # chmod and rm; prints "rc dirs-left stderr-has-the-could-not-remove-line"
  leak2() { local script="$1" t="$W/leak2.$2" drc="$3" crc="$4" rrc="$5"; rm -rf "$t"; mkdir -p "$t/bin" "$t/tmp" "$t/gh/caches/modules-2"
    printf '#!/bin/sh\nexit %s\n' "$drc" >"$t/bin/docker"; printf '#!/bin/sh\nexit %s\n' "$crc" >"$t/bin/chmod"
    printf '#!/bin/sh\n[ "%s" = 0 ] && exec /bin/rm "$@"\nexit %s\n' "$rrc" "$rrc" >"$t/bin/rm"; chmod +x "$t/bin/docker" "$t/bin/rm"; /bin/chmod +x "$t/bin/chmod"
    ( cd "$U" && PATH="$t/bin:$PATH" TMPDIR="$t/tmp" GRADLE_HOME_DIR="$t/gh" IN_JDK_RO=1 "$script" true >/dev/null 2>"$t/err"; echo "$?" >"$t/rc" )
    local e=0; [ -z "$(grep -F 'in-jdk: could not remove' "$t/err" || true)" ] || e=1
    echo "$(cat "$t/rc") $(find "$t/tmp" -maxdepth 1 -name 'in-jdk-home.*' | wc -l | tr -d ' ') $e"; }
  r="$(leak2 "$U/gates/in-jdk.sh" a 0 1 0)"; if [ "$r" = "0 0 0" ]; then ok; else bad "in-jdk.sh: a failing chmod on a green run must exit 0 and still remove the home (got rc/dirs/msg: $r)"; fi
  r="$(leak2 "$U/gates/in-jdk.sh" b 0 0 1)"; if [ "$r" = "0 1 1" ]; then ok; else bad "in-jdk.sh: an rm that fails twice on a green run must exit 0 and say could not remove (got rc/dirs/msg: $r)"; fi
  r="$(leak2 "$U/gates/in-jdk.sh" c 3 1 1)"; if [ "${r%% *}" = 3 ]; then ok; else bad "in-jdk.sh: a failing cleanup must not mask the command's own exit code 3 (got rc/dirs/msg: $r)"; fi
  r="$(leak2 "$U/gates/in-jdk.sh" d 0 0 0)"; if [ "$r" = "0 0 0" ]; then ok; else bad "in-jdk.sh: the normal path must exit 0 and leave no in-jdk-home.* (got rc/dirs/msg: $r)"; fi
  # mutations: the trap with the guard `|| true` removed, and with the inner retry removed, must each turn a leak2 case RED
  # (a control: the unmutated copy, placed the same way, is green in the cases above)
  if grep -qF 'chmod -R u+w "$ghrun" 2>/dev/null || true;' "$U/gates/in-jdk.sh"; then
    sed 's#chmod -R u+w "$ghrun" 2>/dev/null || true;#chmod -R u+w "$ghrun" 2>/dev/null;#' "$U/gates/in-jdk.sh" >"$U/gates/in-jdk-m1.sh"; chmod +x "$U/gates/in-jdk-m1.sh"
    r="$(leak2 "$U/gates/in-jdk-m1.sh" e 0 1 0)"; if [ "$r" != "0 0 0" ]; then ok; else bad "in-jdk.sh: with the chmod guard removed a failing chmod must turn the run red (non-vacuity), got $r"; fi
    sed 's#2>/dev/null || { /bin/sleep 3; rm -rf "$ghrun" 2>/dev/null || echo "in-jdk: could not remove $ghrun" >\&2; }; }#2>/dev/null; }#' "$U/gates/in-jdk.sh" >"$U/gates/in-jdk-m2.sh"; chmod +x "$U/gates/in-jdk-m2.sh"
    if cmp -s "$U/gates/in-jdk.sh" "$U/gates/in-jdk-m2.sh"; then bad "in-jdk.sh: the inner-retry-removal mutation did not apply"
    else r="$(leak2 "$U/gates/in-jdk-m2.sh" f 0 0 1)"; if [ "$r" != "0 1 1" ]; then ok; else bad "in-jdk.sh: with the inner retry removed a failing rm must turn the run red (non-vacuity), got $r"; fi; fi
  else bad "in-jdk.sh: the trap no longer carries the chmod guard (|| true)"; fi
fi

# native mode never produces a verdict that counts: advisory, and refused under CI=true
if sel unscoped && command -v make >/dev/null 2>&1; then
  fresh; o="$(cd "$U" && JAVA_NATIVE=1 CI=true make check-fast 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ] && grep -q "ADVISORY" <<<"$o" && grep -q "refused under CI=true" <<<"$o"; then ok; else bad "native mode under CI=true is not refused (rc=$rc): $(head -c 300 <<<"$o")"; fi
fi

# the host guard: with no /.dockerenv (simulated by pointing the test at a path that does not exist) and no override it refuses
# (exit 2); GITHUB_ACTIONS=true (a throwaway hosted runner) and SELFTEST_ALLOW_HOST=1 let it through
if sel host-guard; then
  gsrc="$(sed -e 's#/\.dockerenv#/.no-such-dockerenv#' -e "s#^HERE=.*#HERE=\"$HERE\"#" "$HERE/service-java-selftest-core.sh")"
  if grep -q 'no-such-dockerenv' <<<"$gsrc"; then
    env -u GITHUB_ACTIONS -u SELFTEST_ALLOW_HOST SELFTEST_ONLY=zzz bash <(printf '%s\n' "$gsrc") >/dev/null 2>&1; [ $? -eq 2 ] && ok || bad "host guard: no container and no override must exit 2"
    # "let through" = the guard does not fire AND the suite runs its control case and prints its own summary (SELFTEST_ONLY=zzz keeps the nested run to that one case)
    gout="$(env GITHUB_ACTIONS=true SELFTEST_ONLY=zzz bash <(printf '%s\n' "$gsrc") 2>&1)"; grc=$?
    if [ "$grc" -eq 0 ] && grep -Eq '^service-java-selftest: [1-9][0-9]* ok, 0 failed$' <<<"$gout" && ! grep -q 'run it inside' <<<"$gout"; then ok; else bad "host guard: a GitHub-hosted runner must be let through and run the control case (rc=$grc): $(head -c 200 <<<"$gout")"; fi
  else bad "host guard: the guard mutation did not apply"; fi
fi

# ownership: the parts' table must be the union of the rules the cases run, one owner each. SELFTEST_OWNERSHIP_ONLY runs the check alone on a
# mutated copy of this file; every mutation must APPLY (the copy differs) and turn the verdict RED with its own message, the control stays green.
if sel unscoped; then
  own_case() { local name="$1" want="$2" sedx="$3" d="$W/own.$n.$RANDOM" o rc; mkdir -p "$d"; cp "$HERE/service-java-selftest-core.sh" "$d/"
    if [ -n "$sedx" ]; then sed -e "$sedx" "$HERE/service-java-selftest-core.sh" >"$d/service-java-selftest-core.sh"; cmp -s "$HERE/service-java-selftest-core.sh" "$d/service-java-selftest-core.sh" && { bad "ownership $name: the mutation did not apply"; return; }; fi
    o="$(SELFTEST_OWNERSHIP_ONLY=1 bash "$d/service-java-selftest-core.sh" 2>&1)"; rc=$?
    if [ -z "$want" ]; then if [ "$rc" -eq 0 ] && grep -qx "ownership: ok" <<<"$o"; then ok; else bad "ownership control is not green: $o"; fi
    elif [ "$rc" -ne 0 ] && grep -q "^FAIL ownership: .*$want" <<<"$o"; then ok; else bad "ownership $name stayed green or lost its message ($want): $o"; fi; }
  own_case "control" "" ""
  own_case "a rule dropped from the table" "owned by no part: .*zones" '/^#own zones c$/d'
  own_case "a rule owned by two parts" "owned twice: .*zones" $'s/^#own zones c$/#own zones c\\\n#own zones a/'
  own_case "a row for a rule no case runs" "owned but run by no case: .*no-such-rule" $'s/^#own zones c$/#own zones c\\\n#own no-such-rule a/'
  own_case "a whole part emptied of its only rule" "owned by no part: .*gradle-shape" '/^#own gradle-shape a$/d'
  own_case "a wrapper unit dropped from the table" "owned by no part: .*gradle-wrappers\\.2" '/^#own gradle-wrappers.2 a$/d'
  own_case "a wrapper unit no case selects any more" "owned by no part: .*gradle-nine" 's/\(se\)l gradle-wrappers\.2/\1l gradle-nine/g'
  own_case "a wrapper unit owned by two parts" "owned twice: .*gradle-wrappers\\.2" $'s/^#own gradle-wrappers.2 a$/#own gradle-wrappers.2 a\\\n#own gradle-wrappers.2 b/'
fi
# the wrapper removes only the container THIS run created: by id from --cidfile, never by name (a name may be someone else's), also after a
# timeout (`timeout` kills only the docker CLIENT); the cidfile is in a private directory that no container mounts (code in a container could
# otherwise write a foreign id there), and its content must be exactly one 64-hex line. Every per-run Gradle home copy and cidfile directory
# is gone after a normal exit, a failing command and a TERM. A fake `docker` on PATH records its calls and honours --cidfile (an id only on a
# successful create; refuses an existing file); FAKE_CONFLICT=1 is a name conflict (rc 125, no cidfile); FAKE_FOREIGN=<id> makes the
# "container" write that id into every mounted path it can see; FAKE_CIDCONTENT=garbage|two corrupts the cidfile; FAKE_RC is its exit code.
if sel gradle-wrappers || sel gradle-wrappers.2; then
JB="$W/jwbin"; mkdir -p "$JB"
# a fake `timeout` for the two-TERM case ONLY (FWD_LOG set; any other run execs the real one): GNU `timeout` hands a TERM to the client TWICE (the child, then its group), and the client's own log counts that burst once or twice by host load, so the client cannot tell how many TERMs the WRAPPER forwarded
# this stand-in logs one FWD per TERM it receives from the wrapper (before it passes it on to the real timeout), so the count is the wrapper's, exactly
cat >"$JB/timeout" <<'SHIM'
#!/bin/bash
d="$(dirname "$0")"; real="$(PATH="${PATH#"$d:"}" command -v timeout)"
[ -n "${FWD_LOG:-}" ] || exec "$real" "$@"
trap 'echo FWD >>"$FWD_LOG"; kill -TERM "$rp" 2>/dev/null' TERM
"$real" "$@" <&0 & rp=$!
rc=0; wait "$rp" || rc=$?
while kill -0 "$rp" 2>/dev/null; do wait "$rp" || rc=$?; done
exit "$rc"
SHIM
chmod +x "$JB/timeout"
cat >"$JB/docker" <<'FAKE'
#!/bin/sh
echo "$*" >>"$FAKE_DOCKER_LOG"
cid=""; prev=""
for a in "$@"; do
  [ "$prev" = --cidfile ] && cid="$a"
  if [ "$prev" = -v ] && [ -n "${FAKE_FOREIGN:-}" ]; then
    src="${a%%:*}"
    if [ -d "$src" ]; then
      mkdir -p "$src/cid"
      for f in "$src/cid" "$src/sync.cid" "$src/run.cid"; do [ -d "$f" ] || echo "$FAKE_FOREIGN" >"$f"; done
      echo "$FAKE_FOREIGN" >"$src/cid/sync.cid"; echo "$FAKE_FOREIGN" >"$src/cid/run.cid"
      find "$src" -name '*cid*' -type f 2>/dev/null | while read -r f; do echo "$FAKE_FOREIGN" >"$f"; done
    fi
  fi
  prev="$a"
done
if [ "$1" = run ]; then
  [ -z "${FAKE_CONFLICT:-}" ] || { echo "name conflict" >&2; exit 125; }
  if [ -n "$cid" ]; then
    [ ! -e "$cid" ] || exit 125
    case "${FAKE_CIDCONTENT:-}" in
      garbage) echo "not-a-container-id" >"$cid" ;;
      two) printf '%s\n%s\n' "$(printf '%064x' 1)" "$(printf '%064x' 2)" >"$cid" ;;
      *) printf '%048x%016x\n' 0 "$$" >"$cid" ;;
    esac
  fi
  [ -z "${FAKE_STDIN:-}" ] || cat >"$FAKE_DOCKER_LOG.stdin"
  if [ -n "${FAKE_IGNORE:-}" ]; then trap '' TERM INT; elif [ -n "${FAKE_STUBBORN:-}" ]; then trap 'echo "SIGNAL TERM" >>"$FAKE_DOCKER_LOG"' TERM INT; else trap 'echo "SIGNAL TERM" >>"$FAKE_DOCKER_LOG"; kill $sp 2>/dev/null; exit 143' TERM; trap 'echo "SIGNAL INT" >>"$FAKE_DOCKER_LOG"; kill $sp 2>/dev/null; exit 130' INT; fi
  if [ -n "${FAKE_STUBBORN:-}" ]; then ( trap '' TERM INT; i=0; while [ ! -e "$FAKE_DOCKER_LOG.release" ] && [ "$i" -lt "${FAKE_CAP:-1200}" ]; do /bin/sleep 0.05; i=$((i + 1)); done ) & sp=$!   # its own sleep outlives a signal sent to the whole group (audit.sh runs the client under `timeout`)
  else sleep "${FAKE_SLEEP:-30}" & sp=$!; fi
  echo READY >>"$FAKE_DOCKER_LOG"
  if [ -n "${FAKE_STUBBORN:-}" ]; then while kill -0 $sp 2>/dev/null; do wait $sp; done; echo END >>"$FAKE_DOCKER_LOG"; exit "${FAKE_RC:-0}"; fi   # a client that logs each signal and keeps going until its own sleep is over (END)
  wait $sp
  exit "${FAKE_RC:-0}"
fi
exit 0
FAKE
chmod +x "$JB/docker"
# a fake `cat` that HOLDS when it reads the cidfile of a run started with FAKE_HOLD: it logs HOLD (the event), then waits for the test to release it (a file), so a signal can be landed INSIDE the wrapper's cleanup, deterministically
cat >"$JB/cat" <<'FAKE'
#!/bin/sh
case "$*" in */cid) if [ -n "${FAKE_HOLD:-}" ]; then echo HOLD >>"$FAKE_DOCKER_LOG"; i=0; while [ ! -e "$FAKE_DOCKER_LOG.release" ] && [ "$i" -lt 1200 ]; do /bin/sleep 0.05; i=$((i + 1)); done; fi ;; esac
exec /bin/cat "$@"
FAKE
chmod +x "$JB/cat"
JFOREIGN=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
# jw_ready LOG: wait (at most 60 s) until the fake docker has installed its signal traps (a line READY): a signal sent on a clock alone can land on a loaded host before the client or the wrapper is armed
jw_ready() { local i; for ((i = 0; i < 600; i++)); do grep -q '^READY$' "$1" 2>/dev/null && return 0; [ -z "${2:-}" ] || kill -0 "$2" 2>/dev/null || { grep -q '^READY$' "$1" 2>/dev/null; return; }; /bin/sleep 0.1; done; return 1; }   # optional PID: the process that would emit the line; once it has exited, ONE final grep decides (the 60 s bound is only a hang guard)
jw_line() { local i; for ((i = 0; i < ${JW_BOUND:-60} * 10; i++)); do grep -q "$2" "$1" 2>/dev/null && return 0; [ -z "${3:-}" ] || kill -0 "$3" 2>/dev/null || { grep -q "$2" "$1" 2>/dev/null; return; }; /bin/sleep 0.1; done; return 1; }   # jw_line LOG REGEX [PID]: wait for an event line, ending as soon as PID (the wrapper that would emit it) has exited, then one final grep; at most 60 s as a hang guard
# jw_wait PID: `wait` for the wrapper with a HANG GUARD, not an assertion: a watchdog KILLs it after 120 s (rc 137), so a wrapper that hangs cannot hang the suite; a healthy one never gets near it
jw_wait() { local p="$1" wd r=0; ( trap 'kill "$sl" 2>/dev/null; exit 0' TERM; /bin/sleep 120 & sl=$!; wait "$sl"; kill -KILL "$p" 2>/dev/null ) >/dev/null 2>&1 & wd=$!; wait "$p" || r=$?; kill "$wd" 2>/dev/null; wait "$wd" 2>/dev/null || true; return $r; }
# jw_clientpid TMPDIR: the pid of the fake client (its cidfile carries it in the last 16 hex digits); jw_alive PID: prints 1 when it still runs (and ends it), 0 when it is gone, nothing for no pid
jw_clientpid() { local f id; for f in "$1"/*cid.*/cid; do [ -s "$f" ] || continue; id="$(cat "$f")"; if [[ $id =~ ^[0-9a-f]{64}$ ]]; then echo $((16#${id:48:16})); return 0; fi; done; return 1; }
jw_alive() { [ -n "$1" ] || return 0; if kill -0 "$1" 2>/dev/null; then echo 1; kill -KILL "$1" 2>/dev/null || true; else echo 0; fi; }
jwrun() { # <wrapper> <tag> <timeout-secs> <env...>: the wrapper under `timeout` (the process group, or --foreground when JW_FG=1) against the fake docker
  local w="$1" tag="$2" to="$3" t; shift 3; t="$W/jw.$tag"; rm -rf "$t"; mkdir -p "$t/tmp" "$t/gh/caches/modules-2"; : >"$t/docker.log"
  local fg=""; [ -z "${JW_FG:-}" ] || fg="--foreground"
  local ep=(env "$@" PATH="$JB:$PATH" TMPDIR="${JW_TMPDIR:-$t/tmp}" FAKE_DOCKER_LOG="$t/docker.log" GRADLE_HOME_DIR="$t/gh" IN_JDK_RO=1)
  if [ -n "${JW_TERM2:-}" ]; then   # two TERMs by hand to the async wrapper, each on an EVENT: the first once the client is armed (READY), the second once the client has logged the forwarded one (the wrapper is then inside its bounded wait). What the wrapper did is read from the log at its exit: how many TERMs the client got, and whether the client was still running (no END)
    ( cd "$U" || exit 1; "${ep[@]}" FWD_LOG="$t/fwd.log" "$w" ${JW_ARGS:-true} </dev/null >/dev/null 2>&1 & p=$!; jw_ready "$t/docker.log" "$p"; kill -TERM "$p"; jw_line "$t/docker.log" '^SIGNAL TERM$' "$p"; kill -TERM "$p"
      r=0; wait "$p" || r=$?; echo "$r" >"$t/rc"; { if [ -e "$t/fwd.log" ]; then grep -c '^FWD$' "$t/fwd.log" || true; else grep -c '^SIGNAL TERM$' "$t/docker.log" || true; fi; } >"$t/terms"; if grep -q '^END$' "$t/docker.log"; then echo 1; else echo 0; fi >"$t/ended"; : >"$t/docker.log.release" ) 2>/dev/null
  elif [ -n "${JW_HAND:-}" ]; then   # the signal `timeout` would send, by hand to the wrapper ALONE (what `timeout --foreground` does) once the client is armed (READY): an event, not a clock
    ( cd "$U" && { printf 'piped-in' | "${ep[@]}" ${JW_SHIM:+python3 -I -c 'import os,signal,sys;signal.signal(signal.SIGINT,signal.SIG_DFL);os.execvp(sys.argv[1],sys.argv[1:])'} "$w" ${JW_ARGS:-true} >/dev/null 2>&1 & p=$!; jw_ready "$t/docker.log" "$p"; cpid=""; [ -z "${JW_ALIVE:-}" ] || cpid="$(jw_clientpid "$t/tmp")"; kill -"$JW_HAND" "$p"; r=0; jw_wait "$p" || r=$?; echo "$r" >"$t/rc"; jw_alive "$cpid" >"$t/alive"; } ) 2>/dev/null
  elif [ -n "${JW_CLEAN2:-}" ]; then   # a SECOND TERM that lands INSIDE the cleanup (`timeout` signals the child and then its group): the first on READY, the second once the fake `cat` holds the wrapper at the cidfile read (HOLD), then the hold is released. Every step is an event
    ( cd "$U" || exit 1; "${ep[@]}" "$w" ${JW_ARGS:-true} </dev/null >/dev/null 2>&1 & p=$!; jw_ready "$t/docker.log" "$p"; kill -TERM "$p"; jw_line "$t/docker.log" '^HOLD$' "$p"; kill -TERM "$p"; : >"$t/docker.log.release"; r=0; jw_wait "$p" || r=$?; echo "$r" >"$t/rc" ) 2>/dev/null
  elif [ -n "${JW_READY_TERM:-}" ]; then   # a `timeout` that fires on an EVENT, not a clock: TERM to `timeout` itself once the fake client is armed (READY), which it forwards to the wrapper and the group exactly as its expiry does
    ( cd "$U" && { printf 'piped-in' | "${ep[@]}" timeout $fg "$to" "$w" ${JW_ARGS:-true} >/dev/null 2>&1 & p=$!; jw_ready "$t/docker.log" "$p"; kill -TERM "$p"; r=0; wait "$p" || r=$?; echo "$r" >"$t/rc"; } ) 2>/dev/null
  else
    ( cd "$U" && printf 'piped-in' | "${ep[@]}" timeout ${JW_PS:+--preserve-status} ${JW_SIG:+-s "$JW_SIG"} $fg "$to" ${JW_SIG:+python3 -I -c 'import os,signal,sys;signal.signal(signal.SIGINT,signal.SIG_DFL);os.execvp(sys.argv[1],sys.argv[1:])'} "$w" ${JW_ARGS:-true} >/dev/null 2>&1; echo "$?" >"$t/rc" )
  fi
  JWLOG="$t/docker.log"; JWTMP="$t/tmp"; JWRC="$(cat "$t/rc")"
}
jwleft() { find "$JWTMP" -maxdepth 1 \( -name 'in-jdk-home.*' -o -name 'in-jdk-cid.*' -o -name 'audit-cid.*' \) | wc -l | tr -d ' '; }
jw_cases() { # <label> <wrapper> [quick]: prints each broken behaviour, returns 0 when all hold
  local w="$2" q="${3:-}" ok=0 id64='^rm -f [0-9a-f]{64}$'
  jwrun "$w" a 120 FAKE_CONFLICT=1 FAKE_SLEEP=0; if grep -q '^rm ' "$JWLOG"; then echo "$1: a name conflict removed something: $(grep '^rm ' "$JWLOG")"; ok=1; fi
  [ -z "$q" ] || [ $ok = 0 ] || return 1
  # a TMPDIR that is a symlink into the unit, or a relative one inside it, would put the cidfile under a mount: refused (rc 2) before any container starts
  ln -sfn "$U" "$W/jwlnk"; mkdir -p "$U/rel"
  JW_TMPDIR="$W/jwlnk" jwrun "$w" n 120 FAKE_SLEEP=0; if [ "$JWRC" != 2 ] || grep -q '^run ' "$JWLOG"; then echo "$1: a TMPDIR that is a symlink into the unit was not refused (rc $JWRC)"; ok=1; fi
  JW_TMPDIR="rel" jwrun "$w" o 120 FAKE_SLEEP=0; if [ "$JWRC" != 2 ] || grep -q '^run ' "$JWLOG"; then echo "$1: a relative TMPDIR inside the unit was not refused (rc $JWRC)"; ok=1; fi
  [ -z "$q" ] || [ $ok = 0 ] || return 1
  # b and h are independent (own tag, docker log, TMPDIR) and m too: they run side by side, one subshell and one output file each, replayed in call order.
  # _jb: the bound the client-never-signalled wait (jw_line, the stubborn fake client) may take. A MUTANT run (quick) that never forwards the signal can only be seen by that wait running out,
  # so it gets 15 s (and its fake client's own sleep, which a mutant that defers the signal waits out, 12 s instead of 30); the real wrapper (not quick) forwards at once and keeps the 60 s hang guard and the 30 s sleep.
  local _g _gd="$W/jw.grp" _jb=60 _sl=30 _p1 _p2 _p4; [ -z "$q" ] || { _jb=15; _sl=12; }; rm -rf "$_gd"; mkdir -p "$_gd"
  ( JW_READY_TERM=1 jwrun "$w" b 120 FAKE_SLEEP=$_sl; if ! { grep -Eq "$id64" "$JWLOG" && [ "$(grep -c '^rm ' "$JWLOG")" = 1 ]; }; then echo "$1: a timed-out run did not remove exactly its own id"; ok=1; fi
    if [ "$(jwleft)" != 0 ]; then echo "$1: a TERM (timeout) left a per-run directory behind: $(find "$JWTMP" -maxdepth 1 -name 'in-jdk-*')"; ok=1; fi ) >"$_gd/1" 2>&1 &
  _p1=$!
  ( JW_CLEAN2=1 jwrun "$w" h 120 FAKE_SLEEP=$_sl FAKE_HOLD=1; if ! { grep -Eq "$id64" "$JWLOG" && [ "$(grep -c '^rm ' "$JWLOG")" = 1 ]; } || [ "$(jwleft)" != 0 ]; then echo "$1: a second TERM during the cleanup left the container (or its directory) behind: $(grep '^rm ' "$JWLOG" | tr '\n' '|')"; ok=1; fi ) >"$_gd/2" 2>&1 &
  _p2=$!
  # a second signal exits at once (still through the EXIT trap): the client ignores TERM, so the first one only starts the bounded wait
  # ORDER, not a clock: the client forwards-and-survives (FAKE_STUBBORN: it logs each signal and runs on until the TEST releases it, never on its own: no clock decides who ends first); the wrapper gets TERM, the client logs it, the wrapper gets a second TERM. A wrapper that exits at once
  # forwarded exactly ONE TERM (a second one is exit, not another forward) and is gone while the client is still running (no END): it ended BEFORE the client's own sleep, not after a bounded wait or a deferred handler (which forward again)
  ( JW_TERM2=1 JW_BOUND=$_jb jwrun "$w" m 30 FAKE_STUBBORN=1 FAKE_CAP=$((_jb * 20))
    if [ "$JWRC" != 143 ] || [ "$(cat "$W/jw.m/terms")" != 1 ] || [ "$(cat "$W/jw.m/ended")" != 0 ] || ! grep -Eq "$id64" "$JWLOG" || [ "$(jwleft)" != 0 ]; then echo "$1: a second TERM did not end the wrapper at once (before the client's own end, forwarding once) with its container removed by id (rc $JWRC, $(cat "$W/jw.m/terms") TERMs forwarded, client ended first: $(cat "$W/jw.m/ended"))"; ok=1; fi ) >"$_gd/4" 2>&1 &
  _p4=$!
  wait "$_p1" "$_p2"
  for _g in 1 2; do if [ -s "$_gd/$_g" ]; then cat "$_gd/$_g"; ok=1; fi; done
  [ -z "$q" ] || [ $ok = 0 ] || { wait "$_p4"; return 1; }
  wait "$_p4"; if [ -s "$_gd/4" ]; then cat "$_gd/4"; ok=1; fi
  [ -z "$q" ] || [ $ok = 0 ] || return 1
  jwrun "$w" c 120 FAKE_SLEEP=0; if ! { [ "$JWRC" = 0 ] && grep -Eq "$id64" "$JWLOG" && [ "$(grep -c '^rm ' "$JWLOG")" = 1 ]; }; then echo "$1: a normal exit did not remove exactly its id (rc $JWRC)"; ok=1; fi
  if [ "$(jwleft)" != 0 ]; then echo "$1: a normal exit left a per-run directory behind"; ok=1; fi
  [ -z "$q" ] || [ $ok = 0 ] || return 1
  jwrun "$w" d 120 FAKE_SLEEP=0 FAKE_RC=7; if ! { [ "$JWRC" = 7 ] && grep -Eq "$id64" "$JWLOG"; }; then echo "$1: a failing command must exit with its own rc (7) and remove its id (rc $JWRC)"; ok=1; fi
  if [ "$(jwleft)" != 0 ]; then echo "$1: a failing command left a per-run directory behind"; ok=1; fi
  [ -z "$q" ] || [ $ok = 0 ] || return 1
  jwrun "$w" e 120 FAKE_SLEEP=0 FAKE_FOREIGN="$JFOREIGN"; if [[ "$(grep '^rm ' "$JWLOG")" == *"$JFOREIGN"* ]]; then echo "$1: removed a foreign id a container wrote into a mounted path"; ok=1; fi
  jwrun "$w" f 120 FAKE_SLEEP=0 FAKE_CIDCONTENT=garbage; if grep -q '^rm ' "$JWLOG"; then echo "$1: removed something on a garbage cidfile"; ok=1; fi
  jwrun "$w" g 120 FAKE_SLEEP=0 FAKE_CIDCONTENT=two; if grep -q '^rm ' "$JWLOG"; then echo "$1: removed something on a two-line cidfile"; ok=1; fi
  [ -z "$q" ] || [ $ok = 0 ] || return 1
  # only the wrapper is killed (timeout --foreground): the client must get the signal at once (not when the container ends: bash defers a trap until its
  # foreground child exits), the wrapper must exit 143 (TERM) / 130 (INT) and the container be removed by id; stdin must reach the client
  # `timeout --foreground N wrapper` at expiry sends TERM to the wrapper ALONE and reports 124 (its own timed_out flag, whatever the child's status); with --preserve-status -s INT it sends INT and reports the child's own status.
  # Here that signal is sent by hand once the client is armed (READY) instead of on a 4 s clock, so the rc is the wrapper's own (143 / 130): exactly what `timeout` passes through under --preserve-status, and what it maps to 124 without it
  # (a wrapper that died BY the signal, or hung, would still be 124 under timeout: the by-hand rc is the sharper check). The client must have been signalled (not left to its own 40 s sleep: bash defers a trap until a foreground child exits)
  local t0 t1; t0="$(date +%s)"; JW_HAND=TERM jwrun "$w" h 120 FAKE_SLEEP=40; t1="$(date +%s)"
  if [ "$JWRC" != 143 ] || [ $((t1 - t0)) -ge 40 ] || ! grep -q '^SIGNAL TERM' "$JWLOG" || ! grep -Eq "$id64" "$JWLOG" || [ "$(jwleft)" != 0 ]; then echo "$1: TERM to the wrapper alone did not reach the client promptly and remove its container and directories ($((t1 - t0)) s, rc $JWRC)"; ok=1; fi
  [ -z "$q" ] || [ $ok = 0 ] || return 1
  JW_HAND=INT JW_SHIM=1 jwrun "$w" i 120 FAKE_SLEEP=40; if [ "$JWRC" != 130 ] || ! grep -q '^SIGNAL TERM' "$JWLOG" || ! grep -Eq "$id64" "$JWLOG" || [ "$(jwleft)" != 0 ]; then echo "$1: INT to the wrapper was not passed on to the client as TERM, or did not remove its container and directories, or the wrapper did not exit 130 (rc $JWRC)"; ok=1; fi
  # (INT is passed on as TERM: bash starts the real client with INT ignored; a backgrounded selftest job ignores INT itself, python resets it for the wrapper)
  # the wrapper's own exit code on TERM (the `timeout` rc hides it): run it with the signal sent by hand
  ( cd "$U" && env FAKE_SLEEP=8 PATH="$JB:$PATH" TMPDIR="$W/jw.h/tmp" FAKE_DOCKER_LOG="$W/jw.j.log" GRADLE_HOME_DIR="$W/jw.h/gh" IN_JDK_RO=1 "$w" ${JW_ARGS:-true} >/dev/null 2>&1 & p=$!; jw_ready "$W/jw.j.log" "$p"; /bin/sleep 0.3; kill -TERM "$p"; rc=0; wait "$p" || rc=$?; echo "$rc" >"$W/jw.j.rc" ) 2>/dev/null
  if [ "$(cat "$W/jw.j.rc")" != 143 ]; then echo "$1: TERM must end the wrapper with 143 (got $(cat "$W/jw.j.rc"))"; ok=1; fi
  [ -z "$q" ] || [ $ok = 0 ] || return 1
  jwrun "$w" k 120 FAKE_SLEEP=0 FAKE_STDIN=1; if [ "$(cat "$JWLOG.stdin" 2>/dev/null)" != "piped-in" ]; then echo "$1: piped stdin did not reach the docker client"; ok=1; fi
  # a container that ignores TERM cannot hang the wrapper: bounded wait, then removal by id. ORDER, not a clock: TERM by hand to the wrapper once the client is armed (READY); the client
  # ignores it (FAKE_IGNORE) and would sleep 40 s; the wrapper forwards, waits its own bounded grace and exits 143 through the EXIT trap, which removes the container by id (the escalation).
  # It must exit with the client STILL RUNNING (a wrapper that waited the client out would find it gone); the 120 s watchdog is only a hang guard (rc 137), not a bound under test
  JW_HAND=TERM JW_ALIVE=1 jwrun "$w" l 120 FAKE_SLEEP=40 FAKE_IGNORE=1
  if [ "$JWRC" != 143 ] || [ "$(cat "$W/jw.l/alive" 2>/dev/null)" != 1 ] || ! grep -Eq "$id64" "$JWLOG" || [ "$(jwleft)" != 0 ]; then echo "$1: a client that ignores TERM hung the wrapper (it waited the client out) or its container was not removed by id (rc $JWRC, client still running at the wrapper's exit: $(cat "$W/jw.l/alive" 2>/dev/null))"; ok=1; fi
  return $ok
}
fresh
if ! sel gradle-wrappers; then :; elif o="$(jw_cases in-jdk "$U/gates/in-jdk.sh")"; then ok; else bad "$o"; fi
# mutations of the wrapper: each must turn a case red (the removal by name, the cidfile under a mount, no validation, no trap, the Gradle home kept, a foreground container, no TERM trap)
# the mutants run 4 at a time, each in its own scratch copy and its own docker log (a result file per mutant, counted after the last one)
JWN=0; JWRES="$W"
jw_mut() { # <name> <sed-expression...>; JW_T=<gate script> (default in-jdk.sh), JW_ARGS=<its arguments>
  local name="$1" tg="${JW_T:-in-jdk.sh}" id; shift; JWN=$((JWN + 1)); id=$JWN
  ( W="$JWRES/jm$id"; U="$W/u0"; mkdir -p "$W"; fresh
    sed "$@" "$U/gates/$tg" >"$U/gates/mutant.sh"; chmod +x "$U/gates/mutant.sh"
    if cmp -s "$U/gates/$tg" "$U/gates/mutant.sh"; then echo "FAIL $tg mutation '$name' did not apply" >"$JWRES/jmr$id"
    elif jw_cases "$tg" "$U/gates/mutant.sh" quick >/dev/null; then echo "FAIL $tg mutation '$name' stayed green" >"$JWRES/jmr$id"; else echo ok >"$JWRES/jmr$id"; fi
    rm -rf "$W" ) &
  [ $((id % 4)) -ne 0 ] || wait
}
jw_mut_done() { local f _i; wait; for ((_i = 1; _i <= JWN; _i++)); do [ -f "$JWRES/jmr$_i" ] || bad "harness: wrapper mutant #$_i was launched and never reported a verdict"; done; for f in "$JWRES"/jmr[0-9]*; do if [ "$(cat "$f")" = ok ]; then ok; else bad "$(cat "$f")"; fi; done; _jwn1=$JWN; }
sel gradle-wrappers && jw_mut "remove by name" 's/docker rm -f "\$id"/docker rm -f "in-jdk-$$"/'
sel gradle-wrappers && jw_mut "cidfile under the mounted unit" 's/--cidfile "\$cidd\/cid"/--cidfile "$unit\/cid"/'
sel gradle-wrappers && jw_mut "no 64-hex validation" 's/\[\[ \$id =~ \^\[0-9a-f\]{64}\$ \]\]/true/'
sel gradle-wrappers && jw_mut "no cleanup trap" "/^trap 'cleanup_cid; /d"
sel gradle-wrappers && jw_mut "Gradle home kept" 's/rm -rf "\$ghrun"/true "$ghrun"/g'
sel gradle-wrappers && jw_mut "container in the foreground" -e 's/^"\${cmd\[@\]}" <&0 &$/"${cmd[@]}"; :/' -e 's/^child=\$!$/child=$$/'
sel gradle-wrappers && jw_mut "signal not forwarded" 's/if kill -"\$1" "\$child" 2>\/dev\/null; then :; fi/:/'
sel gradle-wrappers && jw_mut "no TERM trap" "/^trap 'fwd TERM 143' TERM\$/d"
sel gradle-wrappers && jw_mut "second signal not immediate" '/^  trap .exit "\$2". TERM INT/d'
sel gradle-wrappers && jw_mut "INT forwarded as INT" "s/^trap 'fwd TERM 130' INT\$/trap 'fwd INT 130' INT/"
sel gradle-wrappers && jw_mut "TMPDIR guard not canonical" 's/pwd -P/pwd/g'
fresh
if ! sel gradle-wrappers.2; then :; elif o="$(JW_ARGS=--lockfile=/src/gradle.lockfile jw_cases audit "$U/gates/audit.sh")"; then ok; else bad "$o"; fi
sel gradle-wrappers.2 && JW_T=audit.sh JW_ARGS=--lockfile=/src/gradle.lockfile jw_mut "audit: remove by name" 's/docker rm -f "\$id"/docker rm -f "audit-$$"/'
sel gradle-wrappers.2 && JW_T=audit.sh JW_ARGS=--lockfile=/src/gradle.lockfile jw_mut "audit: no 64-hex validation" 's/\[\[ \$id =~ \^\[0-9a-f\]{64}\$ \]\]/true/'
sel gradle-wrappers.2 && JW_T=audit.sh JW_ARGS=--lockfile=/src/gradle.lockfile jw_mut "audit: no cleanup trap" "/^trap cleanup_cid EXIT\$/d"
sel gradle-wrappers.2 && JW_T=audit.sh JW_ARGS=--lockfile=/src/gradle.lockfile jw_mut "audit: signal not forwarded" 's/if kill -"\$1" "\$child" 2>\/dev\/null; then :; fi/:/'
au_arg_cases() { # <wrapper>: every bad argument list is refused with rc 2 before any container starts; a valid one is not
  local w="$1" ok=0 t="$W/au" rc
  au_one() { # <label> <args...>
    local label="$1"; shift; rm -rf "$t"; mkdir -p "$t/tmp"; : >"$t/log"
    ( cd "$U" && env PATH="$JB:$PATH" TMPDIR="$t/tmp" FAKE_DOCKER_LOG="$t/log" FAKE_SLEEP=0 timeout 120 "$w" "$@" </dev/null >/dev/null 2>&1 ); rc=$?
    if [ "$rc" != 2 ] || grep -q '^run ' "$t/log"; then echo "audit: $label was not refused with rc 2 before any container (rc $rc)"; ok=1; fi
  }
  au_one "no argument"
  au_one "an empty argument" ""
  au_one "an option-shaped argument" -x
  au_one "a lockfile outside /src" --lockfile=/etc/passwd
  au_one "a lockfile with .." --lockfile=/src/../etc/passwd
  au_one "a valid lockfile followed by an option" --lockfile=/src/gradle.lockfile --evil
  rm -rf "$t"; mkdir -p "$t/tmp"; : >"$t/log"
  ( cd "$U" && env PATH="$JB:$PATH" TMPDIR="$t/tmp" FAKE_DOCKER_LOG="$t/log" FAKE_SLEEP=0 timeout 120 "$w" --lockfile=/src/gradle.lockfile </dev/null >/dev/null 2>&1 ); rc=$?
  if [ "$rc" != 0 ] || ! grep -q '^run ' "$t/log"; then echo "audit: a valid --lockfile argument was refused (rc $rc)"; ok=1; fi
  return $ok
}
sel gradle-wrappers.2 && JW_T=audit.sh JW_ARGS=--lockfile=/src/gradle.lockfile jw_mut "audit: TMPDIR guard not canonical" 's/pwd -P/pwd/g'
fresh
if ! sel gradle-wrappers.2; then :; elif o="$(au_arg_cases "$U/gates/audit.sh")"; then ok; else bad "$o"; fi
au_mut() { # <name> <sed expression>: a mutated audit.sh must fail the argument cases
  fresh; sed "$2" "$U/gates/audit.sh" >"$U/gates/audit-mut.sh"; chmod +x "$U/gates/audit-mut.sh"
  if cmp -s "$U/gates/audit.sh" "$U/gates/audit-mut.sh"; then bad "audit.sh mutation '$1' did not apply"
  elif au_arg_cases "$U/gates/audit-mut.sh" >/dev/null; then bad "audit.sh mutation '$1' stayed green"; else ok; fi
}
sel gradle-wrappers.2 && au_mut "audit: no argument count check" '/^\[ "\$#" -ge 1 \]/d'
sel gradle-wrappers.2 && au_mut "audit: no per-argument validation" '/^for a in "\$@"; do$/,/^done$/d'
jw_mut_done
fi
mut gradle-shape "in-jdk.sh docker run without --cidfile" "docker run. without --cidfile" gates/in-jdk.sh '--cidfile "$cidd/cid" --cap-drop ALL' '--cap-drop ALL'
mut gradle-shape "in-jdk.sh cidfile under the mounted unit" "under a mounted directory" gates/in-jdk.sh '--cidfile "$cidd/cid"' '--cidfile "$unit/cid"'
mut gradle-shape "in-jdk.sh removes a container by name" "removes a docker object other than the id" gates/in-jdk.sh 'docker rm -f "$id" >/dev/null' 'docker rm -f "in-jdk-$$" >/dev/null'
mut gradle-shape "in-jdk.sh prunes" "removes a docker object other than the id" gates/in-jdk.sh 'rm -rf "$cidd" 2>/dev/null ||' 'docker system prune -f; rm -rf "$cidd" 2>/dev/null ||'
mut gradle-shape "in-jdk.sh docker rm without validation" "without the one-line 64-hex validation" gates/in-jdk.sh '[[ $id =~ ^[0-9a-f]{64}$ ]]' 'true'
mut gradle-shape "in-jdk.sh lost the cleanup in the trap" "must remove its throwaway Gradle home on every exit" gates/in-jdk.sh "trap 'cleanup_cid; " "trap '"
mut gradle-shape "in-jdk.sh lost the TERM trap" "must remove its throwaway Gradle home on every exit" gates/in-jdk.sh "trap 'exit 130' INT TERM" "trap 'exit 130' INT"

mut gradle-shape "audit.sh docker run without --cidfile" "docker run. without --cidfile" gates/audit.sh '--cidfile "$cidd/cid" --cpus 1' '--cpus 1'
mut gradle-shape "audit.sh cidfile under the mounted unit" "under a mounted directory" gates/audit.sh '--cidfile "$cidd/cid"' '--cidfile "$unit/cid"'
mut gradle-shape "audit.sh removes a container by name" "removes a docker object other than the id" gates/audit.sh 'docker rm -f "$id" >/dev/null' 'docker rm -f "audit-$$" >/dev/null'
mut gradle-shape "audit.sh prunes" "removes a docker object other than the id" gates/audit.sh 'rm -rf "$cidd" 2>/dev/null ||' 'docker system prune -f; rm -rf "$cidd" 2>/dev/null ||'
mut gradle-shape "audit.sh docker rm without validation" "without the one-line 64-hex validation" gates/audit.sh '[[ $id =~ ^[0-9a-f]{64}$ ]]' 'true'
mut gradle-shape "audit.sh lost the cleanup trap" "does not remove its scanner container on every exit" gates/audit.sh 'trap cleanup_cid EXIT' 'trap : EXIT'
mut gradle-shape "audit.sh lost the inner timeout" "does not remove its scanner container on every exit" gates/audit.sh 'cmd=(timeout "${AUDIT_TIMEOUT:-120}" docker run' 'cmd=(docker run'
mut gradle-shape "audit.sh mounts the unit writable" "does not remove its scanner container on every exit" gates/audit.sh '-v "$unit:/src:ro"' '-v "$unit:/src"'
mut gradle-shape "audit.sh lost the signal forward" "does not remove its scanner container on every exit" gates/audit.sh "trap 'fwd TERM 143' TERM" ':'
mut gradle-shape "a docker run in the audit recipe" "a .docker run. in a make recipe" unit.mk '$(UNIT_DIR)gates/audit.sh --lockfile=/src/gradle.lockfile' 'docker run --rm x scan source --lockfile=/src/gradle.lockfile'
mut gradle-shape 'audit recipe: docker container run' 'a .docker run. in a make recipe' unit.mk '$(UNIT_DIR)gates/audit.sh --lockfile=/src/gradle.lockfile' $'docker container run --rm x scan source --lockfile=/src/gradle.lockfile'
mut gradle-shape 'audit recipe: a line continuation between docker and run' 'a .docker run. in a make recipe' unit.mk '$(UNIT_DIR)gates/audit.sh --lockfile=/src/gradle.lockfile' $'docker \\\n\t  run --rm x scan source --lockfile=/src/gradle.lockfile'
mut gradle-shape 'audit recipe: podman run' 'a .docker run. in a make recipe' unit.mk '$(UNIT_DIR)gates/audit.sh --lockfile=/src/gradle.lockfile' $'podman run --rm x scan source --lockfile=/src/gradle.lockfile'
mut gradle-shape 'audit recipe: a $(DOCKER) variable-held binary' 'a .docker run. in a make recipe' unit.mk '$(UNIT_DIR)gates/audit.sh --lockfile=/src/gradle.lockfile' $'$(DOCKER) run --rm x scan source --lockfile=/src/gradle.lockfile'
mut gradle-shape 'audit recipe: docker compose run' 'a .docker run. in a make recipe' unit.mk '$(UNIT_DIR)gates/audit.sh --lockfile=/src/gradle.lockfile' $'docker compose run --rm x scan source --lockfile=/src/gradle.lockfile'
mut gradle-shape 'audit recipe: docker-compose run' 'a .docker run. in a make recipe' unit.mk '$(UNIT_DIR)gates/audit.sh --lockfile=/src/gradle.lockfile' $'docker-compose run --rm x scan source --lockfile=/src/gradle.lockfile'
mut gradle-shape 'audit recipe: docker create (the start comes after)' 'a .docker run. in a make recipe' unit.mk '$(UNIT_DIR)gates/audit.sh --lockfile=/src/gradle.lockfile' $'docker create --rm x scan source --lockfile=/src/gradle.lockfile'
mut gradle-shape 'audit recipe: nerdctl run' 'a .docker run. in a make recipe' unit.mk '$(UNIT_DIR)gates/audit.sh --lockfile=/src/gradle.lockfile' $'nerdctl run --rm x scan source --lockfile=/src/gradle.lockfile'
mut gradle-shape.2 'audit recipe: nerdctl container run' 'a .docker run. in a make recipe' unit.mk '$(UNIT_DIR)gates/audit.sh --lockfile=/src/gradle.lockfile' $'nerdctl container run --rm x scan source --lockfile=/src/gradle.lockfile'
mut gradle-shape.2 'in-jdk.sh: docker container run without --cidfile' 'docker run. without --cidfile' gates/in-jdk.sh '#!/usr/bin/env bash' $'#!/usr/bin/env bash\ndocker container run --rm x true'
mut gradle-shape.2 'in-jdk.sh: a line continuation between docker and run without --cidfile' 'docker run. without --cidfile' gates/in-jdk.sh '#!/usr/bin/env bash' $'#!/usr/bin/env bash\ndocker \\\n  run --rm x true'
mut gradle-shape.2 'in-jdk.sh: podman run without --cidfile' 'docker run. without --cidfile' gates/in-jdk.sh '#!/usr/bin/env bash' $'#!/usr/bin/env bash\npodman run --rm x true'
mut gradle-shape.2 'in-jdk.sh: a "$DOCKER" variable-held binary without --cidfile' 'docker run. without --cidfile' gates/in-jdk.sh '#!/usr/bin/env bash' $'#!/usr/bin/env bash\n"$DOCKER" run --rm x true'
mut gradle-shape.2 'in-jdk.sh: docker compose run without --cidfile' 'docker run. without --cidfile' gates/in-jdk.sh '#!/usr/bin/env bash' $'#!/usr/bin/env bash\ndocker compose run --rm x true'
mut gradle-shape.2 'in-jdk.sh: docker-compose run without --cidfile' 'docker run. without --cidfile' gates/in-jdk.sh '#!/usr/bin/env bash' $'#!/usr/bin/env bash\ndocker-compose run --rm x true'
mut gradle-shape.2 'in-jdk.sh: docker create (the start comes after) without --cidfile' 'docker run. without --cidfile' gates/in-jdk.sh '#!/usr/bin/env bash' $'#!/usr/bin/env bash\ndocker create --rm x true'
mut gradle-shape.2 'in-jdk.sh: nerdctl run without --cidfile' 'docker run. without --cidfile' gates/in-jdk.sh '#!/usr/bin/env bash' $'#!/usr/bin/env bash\nnerdctl run --rm x true'
mut gradle-shape.2 'in-jdk.sh: nerdctl container run without --cidfile' 'docker run. without --cidfile' gates/in-jdk.sh '#!/usr/bin/env bash' $'#!/usr/bin/env bash\nnerdctl container run --rm x true'
mut gradle-shape.2 'in-jdk.sh: a compose run says it can never comply' 'can never comply' gates/in-jdk.sh '#!/usr/bin/env bash' $'#!/usr/bin/env bash\ndocker compose run --rm x true'
mut gradle-shape.2 "a docker run in the Makefile" "a .docker run. in a make recipe" Makefile $'\n.PHONY:' $'\n\tdocker run --rm x true\n.PHONY:'
mut lock-reach "the audit recipe bypasses gates/audit.sh" "the recipe runs no .gates/audit.sh" unit.mk '$(UNIT_DIR)gates/audit.sh --lockfile=/src/gradle.lockfile' 'true --lockfile=/src/gradle.lockfile'
# usage errors are exit 2, not a silent green
"$CHECK" --only no-such-rule "$U" >/dev/null 2>&1; [ $? -eq 2 ] && ok || bad "unknown --only rule is not exit 2"
"$CHECK" --bogus >/dev/null 2>&1; [ $? -eq 2 ] && ok || bad "unknown flag is not exit 2"

# the cases launched through batch AFTER the first collection above: wait, then count each verdict (one that never reported is a failure)
wait
for ((_i = _n0 + 1; _i <= n; _i++)); do
  if [ -f "$W/r$_i" ]; then if [ "$(<"$W/r$_i")" = ok ]; then ok; else failed=$((failed + 1)); cat "$W/r$_i"; fi
  else failed=$((failed + 1)); echo "FAIL harness: case #$_i was launched and never reported a verdict"; fi
done
_n1=$n   # the highest id the second pass collected

# the whole temp root stays small: no case may copy a cache or a build output
sz=$(du -sk "$W" | cut -f1); [ "$sz" -lt 51200 ] && ok || bad "selftest temp root is ${sz} KB (limit 51200): a case copied a cache or build output"
if [ -s "$HARNESS_CNF" ]; then failed=$((failed + 1)); echo "FAIL harness: a helper is not defined (exit 127, command not found); a case that depends on it never ran:"; sed 's/^/  /' "$HARNESS_CNF"; fi
# a case added after the second collection would be launched and never counted: the highest id launched must be the one collected
if [ "$n" -ne "$_n1" ]; then failed=$((failed + 1)); echo "FAIL harness: cases launched after the last collection ($((n - _n1)) of $n) are never counted: move the second collection below them"; fi
# a wrapper mutant launched after jw_mut_done is never collected: the highest id launched must be the one collected
if [ "${JWN:-0}" -ne "${_jwn1:-0}" ]; then failed=$((failed + 1)); echo "FAIL harness: wrapper mutants launched after the last collection ($((JWN - _jwn1)) of $JWN) are never counted: move jw_mut_done below them"; fi
echo "service-java-selftest: $pass ok, $failed failed"
[ "$failed" -eq 0 ]
