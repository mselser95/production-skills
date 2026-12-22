#!/usr/bin/env bash
# integration-train-b-selftest.sh -- part b of the integration-train suite (newcf, oracle, sigmid); the file that holds every case, the
# helpers and the part -> sections map is lib/integration-train-fixture.sh. Env, final line and exit status are the suite's:
# TRAIN_SCRIPT=, FAILFAST=, SHOWOUT=, ORC_N=; `integration-train selftest: <N> ok, <M> failed, <K> skipped, <S> s`; 0 / 1 / 2.
#
# THIS WRAPPER COUNTS WHAT THE LIBRARY RAN. A helper process the suite starts (the sweep, the oracle, the signal helpers) that dies mid-run
# (a python `communicate(timeout=...)` expiring on a starved runner, say) prints a traceback and leaves the loop that reads its output with FEWER lines: the
# suite then ran fewer cases, reported `0 failed`, and the mutation baseline saw a fall (CI run 48183106484: 532 ok instead of 536, in 97 s instead of 35 s).
# Two checks, run after the library finished, make that loud; each is ONE more case of this suite (the summary line below counts it):
#   - no helper traceback in the whole output;
#   - on Linux, a FULL run (no SECTIONS, FAILFAST or LANES=1) has ok + failed + skipped == the number of cases this part DECLARES (88: measured, and the number the
#     part ran when the baseline was recorded). Another platform skips a different number of blocks, so there only the traceback check applies.
# SELFTEST_COUNT_ONLY=1 prints the declared number and runs nothing. TEST ONLY: ITRAIN_LIB names another copy of the library.
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false   # race-classes GITMAINT: no detached `git maintenance` after a fixture commit while the case copies or removes the repo
declared=88
if [ -n "${SELFTEST_COUNT_ONLY:-}" ]; then echo "integration-train selftest: $declared case(s) declared by part b (Linux full run)"; exit 0; fi
out=$(mktemp "${TMPDIR:-/tmp}/itrain-part-b.XXXXXX") || exit 2
child=""
stop() { [ -z "$child" ] || kill -"$1" "$child" 2>/dev/null; [ -z "$child" ] || wait "$child" 2>/dev/null; rm -f "$out"; exit "$2"; }
trap 'stop TERM 143' TERM
trap 'stop INT 130' INT
trap 'stop HUP 129' HUP
if [ -n "${ITRAIN_LIB:-}" ]; then
  ITRAIN_PART="b" bash "$ITRAIN_LIB" "$@" >"$out" 2>&1 &
else
  ITRAIN_PART="b" bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/integration-train-fixture.sh" "$@" >"$out" 2>&1 &
fi
child=$!
wait "$child"; rc=$?
child=""
cat "$out"
sumre='^integration-train selftest: ([0-9]+) ok, ([0-9]+) failed, ([0-9]+) skipped, ([0-9]+) s$'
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
    echo "FAIL: harness collection: part b ran $((ok + failed + skipped)) of $declared declared cases (ok $ok, failed $failed, skipped $skipped): some case never ran"; collect_bad=1
  fi
  if (( collect_bad )); then failed=$((failed + 1)); [ "$rc" -ne 0 ] || rc=1; else ok=$((ok + 1)); fi
  echo "integration-train selftest: $ok ok, $failed failed, $skipped skipped, $secs s"
fi
rm -f "$out"
exit "$rc"
