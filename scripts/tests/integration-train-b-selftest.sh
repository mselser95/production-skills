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
  # MUTATION CASES on the tool's argument and probe rules: one planted change per COPY of integration-train.py (the same TRAIN_SCRIPT the suite
  # accepts); the key fixture must go RED (the real tool refuses it with exit 2 and the named message, the mutant does not). An anchor not found
  # exactly once, or a mutant identical to the original, FAILS loudly (no MUTATION-RED line for it). Skipped when a stub library is in use.
  if [ -z "${ITRAIN_LIB:-}" ]; then
    mroot="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
    MS="$(mktemp -d "${TMPDIR:-/tmp}/itrain-mut-b.XXXXXX")" || exit 2
    export GIT_AUTHOR_NAME=m GIT_AUTHOR_EMAIL=m@m GIT_COMMITTER_NAME=m GIT_COMMITTER_EMAIL=m@m GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
    unset GIT_DIR GIT_WORK_TREE
    mrepo="$MS/repo"; git init -q -b main "$mrepo" && git -C "$mrepo" commit -q --allow-empty -m one && git -C "$mrepo" commit -q --allow-empty -m two \
      && git -C "$mrepo" branch c1 && git -C "$mrepo" branch c1b && git clone -q --depth 1 "file://$mrepo" "$MS/shallow" 2>/dev/null
    mkdir -p "$MS/stdir"; printf '(\n' >"$MS/badre"
    # mutant NAME OLD NEW PATTERN ENVSPEC -- ARGS... : the real tool exits 2 with PATTERN on stderr for ARGS; the mutant must not
    mutant() {
      local name="$1" old="$2" new="$3" pat="$4" envs="$5" m real=0 mutd=0; shift 6; m="$MS/mut-$name.py"
      if ! OLD="$old" NEW="$new" SRC="$mroot/scripts/integration-train.py" OUT="$m" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$mroot/scripts/integration-train.py" "$m"; then
        echo "FAIL [mutation $name]: anchor not found exactly once (or the mutant is identical to the original)"; failed=$((failed + 1)); return 0
      fi
      refuses() { local sc="$1"; shift; ( cd "$MS" && env "$envs" python3 -I -B "$sc" --verify true --log-dir "$MS/logs" "$@" >"$MS/o-$name" 2>"$MS/e-$name" ); [ $? -eq 2 ] && grep -q -- "$pat" "$MS/e-$name"; }
      refuses "$mroot/scripts/integration-train.py" "$@" && real=1
      refuses "$m" "$@" || mutd=1
      if [ $real -eq 1 ] && [ $mutd -eq 1 ]; then ok=$((ok + 1)); echo "MUTATION-RED: $name"; else failed=$((failed + 1)); echo "FAIL [mutation $name not RED] (real refuses=$real, mutant accepts=$mutd)"; fi
    }
    # 1. the same-commit refusal dropped -> two names of one commit would join as two candidates
    mutant same-commit-allowed 'if sha in seen:' 'if False:' 'same commit' 'X=1' -- --repo "$mrepo" --base main c1 c1b
    # 2. the --state-is-a-directory refusal dropped -> the state path would fail later with a different message
    mutant state-dir-allowed 'if os.path.isdir(s):' 'if False:' 'is a directory' 'X=1' -- --repo "$mrepo" --base main --state "$MS/stdir" c1
    rm -rf "$MS"
    [ "$failed" -eq 0 ] || [ "$rc" -ne 0 ] || rc=1
  fi
  echo "integration-train selftest: $ok ok, $failed failed, $skipped skipped, $secs s"
fi
rm -f "$out"
exit "$rc"
