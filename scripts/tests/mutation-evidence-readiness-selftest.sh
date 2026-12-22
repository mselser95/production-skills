#!/usr/bin/env bash
# mutation-evidence-readiness-selftest.sh -- scripts/mutation-evidence-readiness.sh answers READY only when the whole flip rule of
# docs/adr/0009-mutation-evidence-required.md holds. Fixtures: two suites (sa carries a case, sd is in debt), three green run dirs, a reviewed notreal file.
#   base      all conditions met -> READY, rc 0
#   runs      two dirs only -> NOT-READY (fewer than 3 runs)
#   green     one run's conclusion is failure -> NOT-READY
#   zero      a non-debt suite with red=0 in ONE of the runs -> NOT-READY; a missing record likewise
#   grow      mutsecs 6 -> NOT-READY; mutsecs absent -> NOT-READY (unmeasured); 5 is fine
#   notreal   a notreal row with no reviewed: field, or no file -> NOT-READY
#   debt      the debt suite has NO record and that does not matter
#   writer    scripts/mutred-record.sh (the ONE writer) records secs and mutsecs = max(0, secs - baseline + 1) from benchmarks/mutation-free-secs.tsv's row, and NO
#             mutsecs for a suite without a baseline row or a run without secs; a record the writer made is read by the readiness script (READY under 5, NOT-READY over)
#   default   the script's default notreal path is a file that exists in the repo
# The last block plants ONE mutation per condition in a scratch copy of the script and demands the matching case stops catching it (prints MUTATION-RED).
# provenance: candidate  ttl: 2027-06-30  pinning: false
# shellcheck disable=SC2016,SC1090,SC2030,SC2031  # the sed programs are literal on purpose; the writer is sourced in a subshell on purpose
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
# the writer (p650): a baseline of 10 s, runs of 13 s (mutsecs 4 -> READY), 20 s (11 -> NOT-READY), no baseline row (unmeasured -> NOT-READY), no secs (unmeasured)
W="$root/scripts/mutred-record.sh"
( . "$W"; type mutred_write >/dev/null 2>&1 ) || { echo "mutation-evidence-readiness-selftest: $W does not define mutred_write" >&2; exit 2; }
mkdir -p "$T/w"; printf '# b\nscripts/tests/sa-selftest.sh\t10\n' >"$T/w/base.tsv"
wrec() { # SUITE SECS: write through the real writer into $T/w/d, print the record's mutsecs line value
  rm -rf "$T/w/d"; ( export SUITE_STAMP_DIR="$T/w/d" MUTRED_BASELINE="$T/w/base.tsv"; . "$W"; mutred_write "$1" 0 2 dg ${2:+"$2"} )
  awk -F'\t' '$1=="mutsecs" {print $2}' "$T/w/d/mutred/$(key "$1").rec"; }
check "writer 13s-10s" 4 "$(wrec scripts/tests/sa-selftest.sh 13)"
check "writer faster than baseline clamps to 0 then +1" 0 "$(wrec scripts/tests/sa-selftest.sh 5)"
check "writer no baseline row" "" "$(wrec scripts/tests/zz-selftest.sh 13)"
check "writer no secs" "" "$(wrec scripts/tests/sa-selftest.sh)"
wfix() { # SECS: a green fixture whose r2 record came from the writer
  mkfix "$1"; cp "$T/w/base.tsv" "$T/w/b2.tsv"; ( export SUITE_STAMP_DIR="$T/$1/r2" MUTRED_BASELINE="$T/w/b2.tsv"; . "$W"; mutred_write scripts/tests/sa-selftest.sh 0 2 dg "$2" ); }
case_wr_ok()   { wfix wr_ok 13;  run "$1" wr_ok;  [[ $RC == 0 && "$OUT" == READY ]]; }
case_wr_slow() { wfix wr_slow 20; run "$1" wr_slow; [[ $RC == 1 && "$OUT" == *"grew 11s"* ]]; }
for c in wr_ok wr_slow; do "case_$c" "$S"; check "case $c" 0 $?; done
check "default notreal path exists" 1 "$(grep -c 'mutation-proof-notreal.tsv' "$S")"; [[ -f "$root/benchmarks/mutation-proof-notreal.tsv" ]]; check "notreal file exists" 0 $?
# mutations of the writer: the +1, the baseline subtraction, the unmeasured guard
wmut() { local name=$1 sedx=$2 m="$T/w/mut-$1.sh"; cp "$W" "$m"; sed -i.b "$sedx" "$m"; rm -f "$m.b"
  if cmp -s "$W" "$m"; then fail=$((fail+1)); echo "FAIL writer mutation $name did not change the script"; return; fi
  local got; rm -rf "$T/w/d"; got=$( export SUITE_STAMP_DIR="$T/w/d" MUTRED_BASELINE="$T/w/base.tsv"; . "$m"; mutred_write scripts/tests/sa-selftest.sh 0 2 dg 13; awk -F'\t' '$1=="mutsecs" {print $2}' "$T/w/d/mutred/$(key scripts/tests/sa-selftest.sh).rec")
  if [[ "$got" == 4 ]]; then fail=$((fail+1)); echo "FAIL writer mutation $name survived"; else ok=$((ok+1)); echo "MUTATION-RED: writer-$name"; fi; }
wmut plusone 's/- b + 1 ))/- b ))/'
m2="$T/w/mut-guard.sh"; sed 's/\[\[ "\$b" =~ \^\[0-9\]+\$ \]\] || return 0/true/' "$W" >"$m2"
if cmp -s "$W" "$m2"; then fail=$((fail+1)); echo "FAIL writer mutation guard did not change the script"
else rm -rf "$T/w/d"; g=$( export SUITE_STAMP_DIR="$T/w/d" MUTRED_BASELINE="$T/w/base.tsv"; . "$m2"; mutred_write scripts/tests/zz-selftest.sh 0 2 dg 13; awk -F'\t' '$1=="mutsecs" {print $2}' "$T/w/d/mutred/$(key scripts/tests/zz-selftest.sh).rec")
  if [[ -z "$g" ]]; then fail=$((fail+1)); echo "FAIL writer mutation guard survived"; else ok=$((ok+1)); echo "MUTATION-RED: writer-guard"; fi; fi
wmut nobaseline 's/m=\$(( \$2 - b + 1 ))/m=$(( $2 + 1 ))/'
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
