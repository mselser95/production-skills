#!/usr/bin/env bash
# service-kotlin-c-selftest.sh -- part c of the service-kotlin selftest: alert-rules, test-sources, lock-reach and the purity / pin / suppression / report / shipped rules (the ownership table of the core lists them).
# The engine and the ownership table (one owner per rule, checked in every part) are service-kotlin-selftest-core.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SELFTEST_PART=c
mp_only="${SELFTEST_ONLY:-}"
. "$HERE/service-kotlin-selftest-core.sh"

# MUTATION CASES (p706b): one planted change per COPY of the gate under test (service-kotlin-check.sh), each copy and the fixture unit it reads live INSIDE one root
# (<tmp>/m-<name>). The anchors must hit exactly once, the copy must parse (bash -n and the embedded python compiled) and differ from the
# original, else FAIL. The real gate must print EXACTLY <real-want> and the mutant EXACTLY <mut-want> (rc plus text); a crash is not RED.
mp_rc=$?
if [ -z "$mp_only" ] && [ -z "${SELFTEST_COUNT_ONLY:-}" ]; then
mp_tmp="$(mktemp -d "${TMPDIR:-/tmp}/service-kotlin-mut.XXXXXX")" || exit 1
mp_tmp="${mp_tmp//\/\//\/}"   # a TMPDIR ending in / would leave // in the path the gate prints (it normalises)
mp_fails=0
mp_sub() { OLD="$2" NEW="$3" SRC="$1" python3 -I -B -c 'import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["SRC"],"w").write(s.replace(o,os.environ["NEW"]))'; }
mp_gate() { env -u GRADLE_USER_HOME bash "$1" --only "$2" "$3" 2>&1 | tr '\n' '|'; printf 'rc=%s' "${PIPESTATUS[0]}"; }
mutant() { # name rule fixture-function gate-old gate-new real-want mut-want
  local md="$mp_tmp/m-$1" r m caught=0
  mkdir -p "$md/unit"; ( cd "$TPL" && tar -c --exclude=.gradle-home --exclude=.gradle --exclude=build --exclude=.git --exclude=.jqwik-database . ) | ( cd "$md/unit" && tar -x )
  cp "$CHECK" "$md/real.sh"; cp "$CHECK" "$md/mut.sh"
  if ! "$3" "$md/unit" "$md" || ! mp_sub "$md/mut.sh" "$4" "$5" || cmp -s "$md/real.sh" "$md/mut.sh" ||
     # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
     ! bash -n "$md/mut.sh" || ! sed -n "/^exec python3 .*<<'PY'\$/,/^PY\$/p" "$md/mut.sh" | sed '1d;$d' >"$md/mut.py" \
     || ! python3 -I -B -c 'import sys; compile(open(sys.argv[1]).read(), "mut", "exec")' "$md/mut.py"; then
    echo "  FAIL [mutation $1]: fixture or anchor not applied exactly once, the mutant is identical, or it does not parse" >&2; mp_fails=$((mp_fails+1)); return 0
  fi
  r="$(mp_gate "$md/real.sh" "$2" "$md/unit")"; m="$(mp_gate "$md/mut.sh" "$2" "$md/unit")"
  if [ "$r" = "${6//@MD@/$md}" ] && [ "$m" = "${7//@MD@/$md}" ]; then caught=1; fi
  if [ "$caught" = 1 ]; then echo "MUTATION-RED: $1"
  else echo "  FAIL [mutation $1 not RED]: real='${r}' want '${6//@MD@/$md}'; mutant='${m}' want '${7//@MD@/$md}'" >&2; mp_fails=$((mp_fails+1)); fi
}
fx_sup() { mkdir -p "$1/src/main/kotlin/zz" && printf '@Suppress("unused")\nval zz = 1\n' >"$1/src/main/kotlin/zz/Zz.kt"; }
fx_abs() { mkdir -p "$1/src/test/kotlin/zz" && printf 'abstract class ZzT {\n    @Test fun t() {}\n}\n' >"$1/src/test/kotlin/zz/ZzT.kt"; }
# 1. @Suppress dropped from the suppression annotations -> a planted @Suppress is called clean
mutant suppressions-suppress-unlisted suppressions fx_sup '(Suppress|SuppressWarnings|OptIn|Generated|Ignore|NullUnmarked|SuppressFBWarnings)' '(SuppressWarnings|OptIn|Generated|Ignore|NullUnmarked|SuppressFBWarnings)' "FAIL suppressions: @Suppress in src/main/kotlin/zz/Zz.kt: a suppression is never allowed (fix the code, not the report)|service-kotlin-check: FAIL 1|rc=1" "service-kotlin-check: ok|rc=0"
# 2. the abstract-test-class refusal switched off -> an abstract class holding a test is called clean
mutant test-sources-abstract-allowed test-sources fx_abs 'if re.search(r"\babstract\s+class\b", code) and re.search(' 'if False and re.search(' "FAIL test-sources: src/test/kotlin/zz/ZzT.kt is an abstract class holding tests: its tests run only through subclasses the check cannot see|service-kotlin-check: FAIL 1|rc=1" "service-kotlin-check: ok|rc=0"
rm -rf "$mp_tmp"
if [ "$mp_fails" -ne 0 ]; then echo "service-kotlin-selftest: ${mp_fails} mutation case(s) failed" >&2; exit 1; fi
fi
exit "$mp_rc"
