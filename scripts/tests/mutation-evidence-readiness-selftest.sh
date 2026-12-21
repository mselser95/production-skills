#!/usr/bin/env bash
# mutation-evidence-readiness-selftest.sh -- scripts/mutation-evidence-readiness.sh answers READY only when the whole flip rule of
# docs/adr/0002-mutation-evidence-required.md holds. Fixtures: two suites (sa carries a case, sd is in debt), three green run dirs, a reviewed notreal file.
#   base      all conditions met -> READY, rc 0
#   runs      two dirs only -> NOT-READY (fewer than 3 runs)
#   green     one run's conclusion is failure -> NOT-READY
#   zero      a non-debt suite with red=0 in ONE of the runs -> NOT-READY; a missing record likewise
#   grow      mutsecs 6 -> NOT-READY; mutsecs absent -> NOT-READY (unmeasured); 5 is fine
#   notreal   a notreal row with no reviewed: field, or no file -> NOT-READY
#   debt      the debt suite has NO record and that does not matter
# The last block plants ONE mutation per condition in a scratch copy of the script and demands the matching case stops catching it (prints MUTATION-RED).
# provenance: candidate  ttl: 2027-06-30  pinning: false
# shellcheck disable=SC2016  # the sed programs are literal on purpose
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../.." && pwd)
tbase=$(cd "${TMPDIR:-/tmp}" 2>/dev/null && pwd -P) || tbase=/tmp
T=$(mktemp -d "$tbase/mer.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT
ok=0 fail=0
check() { if [[ "$2" == "$3" ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL $1 (want '$2' got '$3')"; fi; }
key() { printf '%s' "$1" | { shasum -a 256 2>/dev/null || sha256sum; } | cut -d' ' -f1; }
rec() { # DIR SUITE RC RED [MUTSECS]
  mkdir -p "$1/mutred"; { printf 'suite\t%s\nrc\t%s\nred\t%s\ndigest\td\n' "$2" "$3" "$4"; [[ -n "${5:-}" ]] && printf 'mutsecs\t%s\n' "$5"; } >"$1/mutred/$(key "$2").rec"; }
mkfix() { # NAME: three good run dirs under $T/NAME
  local n=$1 i; rm -rf "${T:?}/$n"; mkdir -p "$T/$n"
  printf 'scripts/tests/sa-selftest.sh\nscripts/tests/sd-selftest.sh\n' >"$T/$n/suites"
  printf '# x\nscripts/tests/sd-selftest.sh\tdebt\tno case yet\n' >"$T/$n/exempt"
  printf '# x\nscripts/tests/old-selftest.sh\tfake\treviewed:2026-12-21\n' >"$T/$n/notreal"
  for i in 1 2 3; do mkdir -p "$T/$n/r$i"; printf 'conclusion\tsuccess\n' >"$T/$n/r$i/run.tsv"; rec "$T/$n/r$i" scripts/tests/sa-selftest.sh 0 2 3; done
}
# run SCRIPT NAME [extra args]: stdout first line + rc, dirs r1 r2 r3 of the fixture
run() { local s=$1 n=$2; shift 2; local o; o=$(bash "$s" --suites "$T/$n/suites" --exempt "$T/$n/exempt" --notreal "$T/$n/notreal" "$@" "$T/$n/r1" "$T/$n/r2" "$T/$n/r3" 2>&1); RC=$?; OUT=$o; }
S="$root/scripts/mutation-evidence-readiness.sh"
# cases: each takes a script path, returns 0 when the script gave the EXPECTED answer
case_base()    { mkfix base;    run "$1" base; [[ $RC == 0 && "$OUT" == READY ]]; }
case_runs()    { mkfix runs;    local o; o=$(bash "$1" --suites "$T/runs/suites" --exempt "$T/runs/exempt" --notreal "$T/runs/notreal" "$T/runs/r1" "$T/runs/r2" 2>&1); [[ $? == 1 && "$o" == NOT-READY* ]]; }
case_green()   { mkfix green;   printf 'conclusion\tfailure\n' >"$T/green/r2/run.tsv"; run "$1" green; [[ $RC == 1 && "$OUT" == *"not a green"* ]]; }
case_zero()    { mkfix zero;    rec "$T/zero/r3" scripts/tests/sa-selftest.sh 0 0 3; run "$1" zero; [[ $RC == 1 && "$OUT" == *"no MUTATION-RED"* ]]; }
case_missing() { mkfix missing; rm -f "$T/missing/r1/mutred/$(key scripts/tests/sa-selftest.sh).rec"; run "$1" missing; [[ $RC == 1 && "$OUT" == *"no record"* ]]; }
case_grow()    { mkfix grow;    rec "$T/grow/r2" scripts/tests/sa-selftest.sh 0 2 6; run "$1" grow; [[ $RC == 1 && "$OUT" == *"grew 6s"* ]]; }
case_unmeas()  { mkfix unmeas;  rec "$T/unmeas/r2" scripts/tests/sa-selftest.sh 0 2; run "$1" unmeas; [[ $RC == 1 && "$OUT" == *unmeasured* ]]; }
case_five()    { mkfix five;    rec "$T/five/r2" scripts/tests/sa-selftest.sh 0 2 5; run "$1" five; [[ $RC == 0 ]]; }
case_notreal() { mkfix notreal; printf 'scripts/tests/z-selftest.sh\tfake\tnot yet\n' >>"$T/notreal/notreal"; run "$1" notreal; [[ $RC == 1 && "$OUT" == *"not reviewed"* ]]; }
case_nofile()  { mkfix nofile;  rm -f "$T/nofile/notreal"; run "$1" nofile; [[ $RC == 1 && "$OUT" == *"missing"* ]]; }
case_failrc()  { mkfix failrc;  rec "$T/failrc/r1" scripts/tests/sa-selftest.sh 1 2 3; run "$1" failrc; [[ $RC == 1 && "$OUT" == *"run failed"* ]]; }
for c in base runs green zero missing grow unmeas five notreal nofile failrc; do "case_$c" "$S"; check "case $c" 0 $?; done
# the debt suite needs no record: the base fixture already has none for sd and is READY
# mutations: NAME CASE SED
mutate() {
  local name=$1 cs=$2 sedx=$3 m="$T/mut-$1.sh"
  cp "$S" "$m"; sed -i.b "$sedx" "$m"; rm -f "$m.b"
  if cmp -s "$S" "$m"; then fail=$((fail+1)); echo "FAIL mutation $name did not change the script"; return; fi
  if "case_$cs" "$m"; then fail=$((fail+1)); echo "FAIL mutation $name survived case $cs"; else ok=$((ok+1)); echo "MUTATION-RED: $name"; fi
}
mutate runs runs 's/^(( \${#dirs\[@\]} >= runs ))/true/'
mutate green green 's/\$1=="conclusion" && \$2=="success" {f=1}/{f=1}/'
mutate zero zero 's/-ge 1 \]\]/-ge 0 ]]/'
mutate missing missing 's/if \[\[ ! -f "\$rec" \]\]; then/if false; then/'
mutate grow grow 's/elif (( ms > grow ))/elif false/'
mutate unmeasured unmeas 's/if \[\[ ! "\$ms" =~ \^\[0-9\]+\$ \]\]; then/if false; then/'
mutate notreal notreal 's/\[\[ -z "\$bad" \]\] ||/true ||/'
mutate nofile nofile 's/if \[\[ ! -f "\$notreal" \]\]; then/if false; then/'
mutate rc failrc 's/\[\[ "\$rc" == 0 \]\] ||/true ||/'
# a mutation that drops the debt skip must break the base case (debt suite has no record)
cp "$S" "$T/mut-debt.sh"; sed -i.b 's/ && continue$/ \&\& :/' "$T/mut-debt.sh"; rm -f "$T/mut-debt.sh.b"
if case_base "$T/mut-debt.sh"; then fail=$((fail+1)); echo "FAIL mutation debt survived"; else ok=$((ok+1)); echo "MUTATION-RED: debt"; fi
echo "$ok ok, $fail fail"; [[ $fail == 0 ]]
