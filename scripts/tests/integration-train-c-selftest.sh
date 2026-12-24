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
declared=579
if [ -n "${SELFTEST_COUNT_ONLY:-}" ]; then echo "integration-train selftest: $declared case(s) declared by part c (Linux full run)"; exit 0; fi
# MUTATION CASES (p726): the collection checks below are the gate here. Each mutant is ONE planted change in its OWN copy of this wrapper, staged INSIDE its own
# root (<tmp>/m-<name>) next to a stub library it runs through ITRAIN_LIB (so a copy never reaches another copy's files, and the nested run skips this block).
# The anchor must hit exactly once, the copy must PARSE (bash -n), and the real copy and the mutant must print EXACTLY the expected rc plus text.
# LANES=1 keeps the Linux-only declared-count check out of the stub runs; a crash is not RED.
# shellcheck disable=SC2016  # anchors are program text, not expansions
mfails=0; mok=0
if [ -z "${ITRAIN_LIB:-}" ]; then
  mtmp=$(mktemp -d "${TMPDIR:-/tmp}/itrain-c-mut.XXXXXX") || exit 2
  mutant() { # name anchor replacement stub-body real-want mutant-want
    local md="$mtmp/m-$1" r m rr mr
    mkdir -p "$md"; cp "${BASH_SOURCE[0]}" "$md/real.sh"
    if ! MA="$2" MB="$3" SRC="$md/real.sh" OUT="$md/mut.sh" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["MA"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["MB"]))' || cmp -s "$md/real.sh" "$md/mut.sh"; then
      echo "  FAIL [mutation $1]: anchor not found exactly once (or the mutant is identical to the original)" >&2; mfails=$((mfails+1)); return 0
    fi
    # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
    if ! bash -n "$md/mut.sh" 2>/dev/null; then echo "  FAIL [mutation $1]: the mutant does not parse" >&2; mfails=$((mfails+1)); return 0; fi
    printf '%s\n' "$4" >"$md/lib.sh"
    r=$(env -u SELFTEST_MUTATIONS_ONLY ITRAIN_LIB="$md/lib.sh" LANES=1 bash "$md/real.sh" 2>&1); rr=$?
    m=$(env -u SELFTEST_MUTATIONS_ONLY ITRAIN_LIB="$md/lib.sh" LANES=1 bash "$md/mut.sh" 2>&1); mr=$?
    if [ "$rr:$r" = "$5" ] && [ "$mr:$m" = "$6" ]; then mok=$((mok+1)); echo "MUTATION-RED: $1"
    else echo "  FAIL [mutation $1 not RED]: real='${rr}:${r}' want '$5'; mutant='${mr}:${m}' want '$6'" >&2; mfails=$((mfails+1)); fi
  }
  SUMLINE='echo "integration-train selftest: 1 ok, 0 failed, 0 skipped, 1 s"'
  # 1. the helper-traceback refusal dropped -> a library whose helper crashed is reported green
  mutant traceback-ignored "if grep -qE '^(Trace"back "if grep -qE '^(NoSuchLine" \
    "echo 'Traceback (most recent call last):'; $SUMLINE" \
    $'1:Traceback (most recent call last):\nintegration-train selftest: 1 ok, 0 failed, 0 skipped, 1 s\nFAIL: harness collection: a helper process crashed (traceback in the output above): the cases that read its output ran short, whatever the summary says\nintegration-train selftest: 1 ok, 1 failed, 0 skipped, 1 s' $'0:Traceback (most recent call last):\nintegration-train selftest: 1 ok, 0 failed, 0 skipped, 1 s\nintegration-train selftest: 2 ok, 0 failed, 0 skipped, 1 s'
  # 2. the HELPER TIMEOUT refusal dropped -> a helper that timed out is reported green
  mutant helper-timeout-ignored "if grep -qE '^HELPER TIMEOUT: ' \"\$out\"; then" "if false; then" \
    "echo 'HELPER TIMEOUT: x'; $SUMLINE" \
    $'1:HELPER TIMEOUT: x\nintegration-train selftest: 1 ok, 0 failed, 0 skipped, 1 s\nFAIL: harness collection: HELPER TIMEOUT: x\nintegration-train selftest: 1 ok, 1 failed, 0 skipped, 1 s' $'0:HELPER TIMEOUT: x\nintegration-train selftest: 1 ok, 0 failed, 0 skipped, 1 s\nintegration-train selftest: 2 ok, 0 failed, 0 skipped, 1 s'
  # 3. the missing-summary refusal dropped -> a group that produced no summary line passes silently
  mutant missing-summary-ignored 'if [ "$miss" -gt 0 ]; then ec''ho' 'if false; then echo' \
    "echo nothing" \
    $'1:nothing\nFAIL: harness collection: 1 group(s) of part c produced no summary line (a helper died before it)' '0:nothing'
  rm -rf "$mtmp"
fi
if [ -n "${SELFTEST_MUTATIONS_ONLY:-}" ]; then [ "$mfails" -eq 0 ]; exit; fi   # TEST ONLY: the mutation cases alone (the proofs run this)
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
# groups' sizes are balanced by measured time, four groups of ~40 s each on a loaded host: base is split in two blocks, base and baseb, which run in separate processes). The signal sweep draws its signal
# instants from the duration of a first run on a QUIET host, so it runs alone, after the others, as the integration-train driver's lane C does.
# SELFTEST_JOBS bounds the fan-out (1 = one group after the other). FAILFAST, SECTIONS, LANES=1 or a stub library (ITRAIN_LIB) keep the one-process run.
groups="base,rm,state,fs newcr,h,iso allcfg,baseb driver,table,callers,unrel"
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
    if [ "${SELFTEST_JOBS:-4}" -le 1 ] || [ "$nrun" -ge "${SELFTEST_JOBS:-4}" ]; then for k in $kids; do wait "$k"; done; kids=""; nrun=0; fi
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
  ok=$((ok + mok))   # the mutation cases above are cases of this part too (after the declared-count check, which counts the library's own)
  echo "integration-train selftest: $ok ok, $failed failed, $skipped skipped, $secs s"
fi
rm -f "$out"
if [ "$mfails" -ne 0 ]; then echo "integration-train-c selftest: $mfails mutation case(s) failed" >&2; rc=1; fi
exit "$rc"
