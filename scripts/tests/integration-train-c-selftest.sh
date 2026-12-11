#!/usr/bin/env bash
# integration-train-c-selftest.sh -- part c of the integration-train suite (everything else); the file that holds every case, the
# helpers and the part -> sections map is lib/integration-train-fixture.sh. Env, final line and exit status are the suite's:
# TRAIN_SCRIPT=, FAILFAST=, SHOWOUT=, ORC_N=; `integration-train selftest: <N> ok, <M> failed, <K> skipped, <S> s`; 0 / 1 / 2.
#
# THIS WRAPPER COUNTS WHAT THE LIBRARY RAN. A helper process the suite starts (the sweep, the oracle, the signal helpers) that dies mid-run
# (a python `communicate(timeout=...)` expiring on a starved runner, say) prints a traceback and leaves the loop that reads its output with FEWER lines: the
# suite then ran fewer cases, reported `0 failed`, and the mutation baseline saw a fall (CI run 48183106484: 532 ok instead of 536, in 97 s instead of 35 s).
# Two checks, run after the library finished, make that loud; each is ONE more case of this suite (the summary line below counts it):
#   - no helper traceback in the whole output;
#   - on Linux, a FULL run (no SECTIONS, FAILFAST or LANES=1) has ok + failed + skipped == the number of cases this part DECLARES (557: measured, and the number the
#     part ran when the baseline was recorded). Another platform skips a different number of blocks, so there only the traceback check applies.
# SELFTEST_COUNT_ONLY=1 prints the declared number and runs nothing. TEST ONLY: ITRAIN_LIB names another copy of the library.
declared=569
if [ -n "${SELFTEST_COUNT_ONLY:-}" ]; then echo "integration-train selftest: $declared case(s) declared by part c (Linux full run)"; exit 0; fi
out=$(mktemp "${TMPDIR:-/tmp}/itrain-part-c.XXXXXX") || exit 2
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
lib=${ITRAIN_LIB:-$here/lib/integration-train-fixture.sh}
kids=""
stop() { local k; for k in $kids; do kill -"$1" "$k" 2>/dev/null; done; for k in $kids; do wait "$k" 2>/dev/null; done; rm -f "$out" "$out".g*; exit "$2"; }
trap 'stop TERM 143' TERM
trap 'stop INT 130' INT
trap 'stop HUP 129' HUP
sumre='^integration-train selftest: ([0-9]+) ok, ([0-9]+) failed, ([0-9]+) skipped, ([0-9]+) s$'
# A FULL run fans part c out over disjoint groups of its sections (each fixture process has its own scratch tree, repositories and counters; the
# groups' sizes are balanced by measured time: base+h ~ 70 s, allcfg+table ~ 50 s, the rest ~ 70 s on a loaded host). The signal sweep draws its signal
# instants from the duration of a first run on a QUIET host, so it runs alone, after the others, as the integration-train driver's lane C does.
# SELFTEST_JOBS bounds the fan-out (1 = one group after the other). FAILFAST, SECTIONS, LANES=1 or a stub library (ITRAIN_LIB) keep the one-process run.
groups="base,h allcfg,table callers,driver,iso,rm,state,unrel,fs,newcr"
if [ -n "${FAILFAST:-}${SECTIONS:-}${ITRAIN_LIB:-}" ] || [ "${LANES:-2}" = 1 ]; then groups="-"; fi
runone() { # group index, group ("-" = the whole part, with the caller's arguments)
    if [ "$2" = - ]; then ITRAIN_PART="c" bash "$lib" "${@:3}" >"$out.g$1" 2>&1; else ITRAIN_PART="c" ITRAIN_SUBSET="$2" bash "$lib" >"$out.g$1" 2>&1; fi
    echo $? >"$out.r$1"
}
i=0; nrun=0; all=""
for g in $groups; do
    i=$((i + 1)); all="$all $i"
    runone "$i" "$g" "$@" &
    kids="$kids $!"; nrun=$((nrun + 1))
    if [ "${SELFTEST_JOBS:-3}" -le 1 ] || [ "$nrun" -ge "${SELFTEST_JOBS:-3}" ]; then for k in $kids; do wait "$k"; done; kids=""; nrun=0; fi
done
for k in $kids; do wait "$k"; done; kids=""
if [ "$groups" != "-" ]; then
    i=$((i + 1)); all="$all $i"
    runone "$i" sweep &
    kids=$!; wait "$kids"; kids=""
fi
# join the groups' outputs in order; their summary lines become ONE
rc=0; tp=0; tf=0; ts=0; tsecs=$SECONDS; miss=0
: >"$out"
for i in $all; do
    grep -Ev "$sumre" "$out.g$i" >>"$out"
    line=$(grep -E "$sumre" "$out.g$i" | tail -n 1)
    r=$(cat "$out.r$i" 2>/dev/null || echo 1)
    if [ "$r" != 0 ] && [ "$rc" -eq 0 ]; then rc=$r; fi
    if [ -z "$line" ]; then miss=$((miss + 1)); continue; fi
    [[ $line =~ $sumre ]]
    tp=$((tp + BASH_REMATCH[1])); tf=$((tf + BASH_REMATCH[2])); ts=$((ts + BASH_REMATCH[3]))
    if [ "$groups" = "-" ]; then tsecs=${BASH_REMATCH[4]}; fi
done
# a group with no summary line is a missing part of the suite: the join says so and adds no summary line unless one group had one
if [ "$miss" -gt 0 ]; then echo "FAIL: harness collection: $miss group(s) of part c produced no summary line (a helper died before it)" >>"$out"; tf=$((tf + miss)); [ "$rc" -ne 0 ] || rc=1; fi
if [ "$miss" -lt "$i" ]; then echo "integration-train selftest: $tp ok, $tf failed, $ts skipped, $tsecs s" >>"$out"; fi
rm -f "$out".g* "$out".r*
cat "$out"
ok=0; failed=0; skipped=0; secs=0; haveline=0
while IFS= read -r l; do
  if [[ $l =~ $sumre ]]; then ok=${BASH_REMATCH[1]}; failed=${BASH_REMATCH[2]}; skipped=${BASH_REMATCH[3]}; secs=${BASH_REMATCH[4]}; haveline=1; fi
done <"$out"
if (( haveline )); then
  collect_bad=0
  if grep -qE '^(Traceback \(most recent call last\)|subprocess\.TimeoutExpired)' "$out"; then
    echo "FAIL: harness collection: a helper process crashed (traceback in the output above): the cases that read its output ran short, whatever the summary says"; collect_bad=1
  fi
  if grep -qE '^HELPER TIMEOUT: ' "$out"; then
    echo "FAIL: harness collection: $(grep -E '^HELPER TIMEOUT: ' "$out" | head -n 1)"; collect_bad=1
  fi
  if [ "$(uname)" = Linux ] && [ -z "${SECTIONS:-}${FAILFAST:-}" ] && [ "${LANES:-2}" != 1 ] && (( ok + failed + skipped != declared )); then
    echo "FAIL: harness collection: part c ran $((ok + failed + skipped)) of $declared declared cases (ok $ok, failed $failed, skipped $skipped): some case never ran"; collect_bad=1
  fi
  if (( collect_bad )); then failed=$((failed + 1)); [ "$rc" -ne 0 ] || rc=1; else ok=$((ok + 1)); fi
  echo "integration-train selftest: $ok ok, $failed failed, $skipped skipped, $secs s"
fi
rm -f "$out"
exit "$rc"
