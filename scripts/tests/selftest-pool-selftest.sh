#!/usr/bin/env bash
# selftest-pool-selftest.sh -- `scripts/evidence-record.sh --run selftests` runs its suites in a bounded worker pool
# (SELFTEST_JOBS) without giving anything up. Proven here, each by a case AND a mutation that turns it RED:
#   - at most SELFTEST_JOBS suites run at once and, given the chance, exactly that many (an append-only +/- event log, so no lock:
#     a mkdir lock was tried first and was NOT mutually exclusive on the container's overlayfs, 9 rmdir failures in 900 rounds);
#     suite 1 waits for suite 3 to FINISH, so the pool really overlaps them and the completion order differs from the list;
#   - the output is the list order, each suite's block whole (nothing interleaves), whatever the completion order;
#   - every suite runs exactly once (side-effect file) and a run id gives exactly one well-formed line per suite (read back
#     through run-once.sh's own resolve-set);
#   - FAILURE RULE: after a failure nothing new starts, the suites already running finish, every failure is reported in list
#     order, the exit status is 1, the summary names how many never started; SELFTEST_JOBS=1 is the old loop byte for byte;
#   - FAIL CLOSED: a worker killed without a verdict is a FAILURE of that suite, a verdict whose output files are gone is one
#     too, and the exactly-once guard fails the step on a missing, a duplicate and an extra record;
#   - INT, TERM and HUP stop the pool (exit 130 / 143 / 129) with two suites that ignore TERM: no worker, suite or grandchild is
#     left, the directory is gone, the summary says "interrupted by <SIG>"; the shutdown runs in the scheduler loop, not in the
#     trap (mutation shutdown-inside-trap), every wait is bounded (unbounded-wait-in-shutdown), and the grace lets a suite's own
#     TERM handler finish (a stand-in for the cache wrapper's shutdown: grace-too-short, shutdown-sends-no-term);
#   - the dead-worker scan (dead-worker-scan-removed) and the guard's "never started and nothing stopped the pool" branch;
#   - the suite itself runs on bash 3.2 (the macOS /bin/bash): its fixture leaves three of the recorder's arrays EMPTY, so the
#     recorder's `${a[@]+"${a[@]}"}` expansions are exercised under `set -u`;
#   - SELFTEST_JOBS=0|abc|-1|01|99999|"1 2" exits 2 before any suite runs; the variable survives the recorder's clean start;
#   - the CPU arithmetic is a COPY of lint-parallel.sh's pick_jobs, pinned equal here;
#   - run-once.sh (hazards of concurrent callers): its git calls never write the index (GIT_OPTIONAL_LOCKS=0), N concurrent
#     invocations on one repository never trip over index.lock nor mark each other +unstable, one record is one append (an id
#     and command too long for that are refused before the gate runs), and two cache-wrapper runs of DIFFERENT suites sharing
#     one cache directory do not collide (entries are keyed by name; the case holds both runs open at once).
# provenance: candidate; ttl: 2027-02-27; pinning: true
# Hermetic: every case is a scratch git repo holding the REAL run-once.sh and gate-run-cached.sh and a copy of the REAL
# evidence-record.sh whose suite arrays are replaced (the neighbour suites do the same), with fake suites the case writes.
# Coordination is by handshake files (a bounded poll for a file is a wait for an event, never an assertion on elapsed time).
# HOME, TMPDIR and XDG_CACHE_HOME are scratch; no network; every recorder run is under a hard cap with stdin from /dev/null.
# Usage: selftest-pool-selftest.sh [--mutations]
#   --mutations  apply ONE mutation at a time to a scratch copy of evidence-record.sh or run-once.sh (the line carrying a
#                `# MUT:<id>` marker, or the line holding a given text) and require the guarding case(s) to go RED; the
#                unmutated copy, placed the same way, must pass them first.
# Env (TEST ONLY): POOL_ER_SUBJECT / POOL_RO_SUBJECT  the evidence-record.sh / run-once.sh under test
#                  POOL_ONLY  space-separated case names to run (used by --mutations)
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail

case ${BASH_SOURCE[0]} in */*) here=$(cd "${BASH_SOURCE[0]%/*}" && pwd) ;; *) here=$(pwd) ;; esac
root=$(cd "$here/../.." && pwd)
SELF="$here/${BASH_SOURCE[0]##*/}"
ER_SUBJECT=${POOL_ER_SUBJECT:-$root/scripts/evidence-record.sh}
RO_SUBJECT=${POOL_RO_SUBJECT:-$root/scripts/run-once.sh}
WRAPPER=$root/scripts/gate-run-cached.sh
LINT=$root/scripts/lint-parallel.sh
[ -r "$ER_SUBJECT" ] && [ -r "$RO_SUBJECT" ] && [ -r "$WRAPPER" ] && [ -r "$LINT" ] || { echo "pool: subject scripts missing" >&2; exit 2; }
[ -n "$(ps -o stat= -p $$ 2>/dev/null)" ] || { echo "pool: ps cannot report a process state here" >&2; exit 2; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset EVIDENCE_RESULTS EVIDENCE_RUN_ID EVIDENCE_IN_GATE EVIDENCE_MAX_AGE EVIDENCE_CLEAN_ENV MAKEFLAGS MFLAGS CI GITHUB_ACTIONS \
  GATE_CACHE GATE_CACHE_DIR GATE_CACHE_LOG GATE_CACHE_EPOCH XDG_CACHE_HOME SELFTEST_JOBS

# canonical base: macOS TMPDIR ends with `/` (a `//` in a path the wrapper checks is refused)
tbase=$(cd "${TMPDIR:-/tmp}" 2>/dev/null && pwd -P) || tbase=/tmp
T=$(mktemp -d "$tbase/selftest-pool-selftest.XXXXXX") || exit 2
LIVE=""
cleanup() {
  local p
  for p in $LIVE; do kill -KILL "$p" 2>/dev/null; done # processes a case recorded and a failing mutant may have left
  case $T in */selftest-pool-selftest.*) rm -rf -- "$T" ;; esac
}
trap cleanup EXIT
mkdir -p "$T/home" "$T/tmp"; export HOME="$T/home" TMPDIR="$T/tmp"

CASES=0; FAILED=0
check() { CASES=$((CASES+1)); if [ "$2" = "$3" ]; then printf '  ok   %-76s %s\n' "$1" "$3"
  else printf '  FAIL %-76s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED+1))
    [ -s "${C:-/nonexistent}/err" ] && { echo "       stderr of the last run:"; head -n 6 "$C/err" | cut -c1-200 | sed 's/^/         /'; }; fi; }
capped() { perl -e 'alarm shift; exec @ARGV' "$@"; }
has() { if [[ "$1" == *"$2"* ]]; then echo yes; else echo no; fi; }
alive() { kill -0 "$1" 2>/dev/null || return 1; case $(ps -o stat= -p "$1" 2>/dev/null) in Z* | '') return 1 ;; esac; return 0; }

# mkrec DEST: the evidence-record.sh under test with the suite list replaced by the scratch suites (everything else is the real code)
# The arrays SUITE_TEMPLATE, SUITE_REQUIRED and CACHED_SUITES are left EMPTY on purpose: the recorder must work with an empty array
# under bash 3.2's `set -u` (its expansions use the `${a[@]+"${a[@]}"}` form), and the pool suite is run there to prove it.
# Two more edits, both one line and both inert for the pool's logic: a case may shorten the grace between TERM and KILL
# (GRACE_STEPS, tenths of a second; the grace case does not), and pool_event leaves $POOL_D/idle the first time the scheduler
# waits for a worker, which is the handshake "the pool is at its limit and has decided not to launch" (t_bound).
mkrec() {
  awk -v gs="${GRACE_STEPS:-}" '
    /^(SUITE_GLOBS|SUITE_TEMPLATE|SUITE_REQUIRED|CACHED_SUITES)=\(/ {
      match($0, /^[A-Z_]+/); n = substr($0, 1, RLENGTH)
      print n "=("
      if (n == "SUITE_GLOBS") print "  '"'"'scripts/tests/*-selftest.sh'"'"'"
      print ")"; skip = 1; next }
    skip { if ($0 ~ /^\)/) skip = 0; next }
    gs != "" && /^POOL_GRACE=/ { print "POOL_GRACE=" gs; next }
    /^pool_event\(\) \{/ { print; print "  [[ -e \"$POOL_D/idle\" ]] || : > \"$POOL_D/idle\""; next }
    { print }' "$ER_SUBJECT" > "$1"
}
GRACE_STEPS=""
# mklib: the helpers every fake suite sources (paths baked in; a bounded poll for a file is a wait for an event)
mklib() {
  cat > "$C/lib.sh" <<EOF
C='$C'
TD='$TD'
wait_file() { local n=0; until [ -e "\$1" ]; do n=\$((n+1)); [ "\$n" -le "\${2:-500}" ] || return 1; sleep 0.02; done; }
wait_pool() { local n=0 f; while :; do for f in "\$TD"/st.*/"\$1"; do if [ "\${2:--e}" "\$f" ]; then printf '%s' "\$f"; return 0; fi; done; n=\$((n+1)); [ "\$n" -le 500 ] || return 1; sleep 0.02; done; }
enter() { echo + >> "\$C/ev"; }
leave() { echo - >> "\$C/ev"; }
inside() { local p m; p=\$(tr -cd + < "\$C/ev" 2>/dev/null | wc -c); m=\$(tr -cd - < "\$C/ev" 2>/dev/null | wc -c); echo \$((p - m)); }
cur_ge() { local n=0; while :; do [ "\$(inside)" -ge "\$1" ] && return 0; n=\$((n+1)); [ "\$n" -le 500 ] || return 1; sleep 0.02; done; }
EOF
}
# newcase NAME: C R TD, a scratch repo with the real runners; suites are added with `suite`, then `commit`
newcase() {
  C="$T/$1"; R="$C/repo"; TD="$C/tmp"
  case $C in "$T"/?*) rm -rf -- "$C" ;; esac
  mkdir -p "$R/scripts/tests" "$TD" "$C/xdg"; : > "$C/ran"
  export TMPDIR="$TD" XDG_CACHE_HOME="$C/xdg"
  cp "$RO_SUBJECT" "$R/scripts/run-once.sh"; cp "$WRAPPER" "$R/scripts/gate-run-cached.sh"
  mkrec "$R/scripts/evidence-record.sh"; mklib
}
suite() { printf '#!/usr/bin/env bash\n. "%s/lib.sh"\nI=%s\necho "$I" >> "%s/ran"\n%s\n' "$C" "$1" "$C" "$2" > "$R/scripts/tests/s$1-selftest.sh"; }
commit() { ( cd "$R" && git init -q . && git add -A && git commit -qm base ) >/dev/null 2>&1; }
# er [VAR=value ...]: the recorder of the case repo; RC
ERCAP=90
er() { ( cd "$R" && capped "$ERCAP" env -u EVIDENCE_RUN_ID -u EVIDENCE_RESULTS -u SELFTEST_JOBS "$@" bash scripts/evidence-record.sh --run selftests ) </dev/null >"$C/out" 2>"$C/err"; RC=$?; }
names() { grep -o '^  s[0-9][0-9]-selftest.sh' "$C/out" | tr -d ' ' | tr '\n' ' '; }
want() { local o="" i; for i in "$@"; do o+="s$i-selftest.sh "; done; printf '%s' "$o"; }
ranlist() { sort "$C/ran" | tr '\n' ' '; }
highwater() { awk '$1 == "+" { c++ } $1 == "-" { c-- } c > m { m = c } END { print m + 0 }' "$C/ev"; } # the most suites inside at once, from the append-only event log
simple() { local i; for i in "$@"; do suite "$i" 'exit 0'; done; }

t_order() {
  newcase order
  suite 01 'wait_file "$C/done.03" || exit 3; echo 01 >> "$C/finished"'
  suite 02 'echo 02 >> "$C/finished"'
  suite 03 'echo 03 >> "$C/finished"; : > "$C/done.03"'
  suite 04 'echo 04 >> "$C/finished"'
  commit; er SELFTEST_JOBS=3
  local fin; fin=$(tr '\n' ' ' < "$C/finished")
  check "order: exit 0 and the summary is the old one" "0 yes" "$RC $(has "$(<"$C/out")" 'selftests: 4 passed')"
  check "order: suite 1 finished AFTER suite 3 (they overlapped), yet the output is in list order" "yes $(want 01 02 03 04)" "$([[ "$fin" == *"03 "*"01 "* ]] && echo yes || echo no) $(names)"
  check "order: every suite exactly once" "01 02 03 04 " "$(ranlist)"
  check "order: nothing on stderr" 0 "$(wc -c < "$C/err" | tr -d ' ')"
}
t_bound() {
  local j
  for j in 1 2 3; do
    newcase "bound$j"
    # the first $j suites hold their slot until all $j are inside AND the scheduler has reached its wait with the pool full (the
    # `idle` file, see mkrec): a pool that ignores the limit never waits before it has launched every suite, so the others are
    # inside by then. No elapsed time is involved.
    # Each holder drops `in.N` and waits for the files of ALL holders (not for a count: a holder that leaves early would hide the others'
    # arrival), then for `idle`.
    # At `idle` a holder counts the pool's .pid files (one is written per launched worker, synchronously): exactly $j in a pool that
    # honours the limit, all five in one that does not (its extras need not have ENTERED yet, so the count, not the overlap, is the proof).
    # The holders leave only after every holder has taken its count.
    local waits="" waits2="" i
    for i in 01 02 03; do
      if [ "${i#0}" -le "$j" ]; then waits="$waits wait_file \"\$C/in.$i\" &&"; waits2="$waits2 wait_file \"\$C/seen.$i\" &&"; fi
    done
    hold() { printf 'enter; : > "$C/in.%s"; %s wait_pool idle >/dev/null || exit 3; ls "$TD"/st.*/*.pid 2>/dev/null | wc -l | tr -d " " > "$C/seen.%s.tmp"; mv "$C/seen.%s.tmp" "$C/seen.%s"; %s true || exit 3; leave' "$1" "$waits" "$1" "$1" "$1" "$waits2"; }
    if [ $j -ge 2 ]; then suite 01 "$(hold 01)"; else suite 01 'enter; leave'; fi # a pool of one is the sequential loop: it has no scheduler to wait for
    if [ $j -ge 2 ]; then suite 02 "$(hold 02)"; else suite 02 'enter; leave'; fi
    if [ $j -ge 3 ]; then suite 03 "$(hold 03)"; else suite 03 'enter; leave'; fi
    suite 04 'enter; leave'
    suite 05 'enter; leave'
    commit; er SELFTEST_JOBS=$j
    check "bound: SELFTEST_JOBS=$j runs five suites, never more than $j at once and exactly $j at the most" "0 $j 01 02 03 04 05 " "$RC $(highwater) $(ranlist)"
    if [ $j -ge 2 ]; then
      check "bound: SELFTEST_JOBS=$j: when the scheduler first waited with the pool full, exactly $j workers had been launched" "$j" "$(cat "$C"/seen.0? 2>/dev/null | sort -u | tr '\n' ' ' | sed 's/ $//')"
    fi
  done
}
t_once_and_runid() {
  newcase runid
  local i; for i in 01 02 03 04 05 06 07 08; do suite $i 'exit 0'; done
  commit; er SELFTEST_JOBS=4 EVIDENCE_RUN_ID=rid1 EVIDENCE_RESULTS="$C/res.tsv"
  local lines uniq unst rs w="" t
  lines=$(wc -l < "$C/res.tsv" | tr -d ' '); uniq=$(cut -f2 "$C/res.tsv" | sort -u | wc -l | tr -d ' '); unst=$(grep -c '+unstable' "$C/res.tsv")
  for i in 01 02 03 04 05 06 07 08; do t=scripts/tests/s$i-selftest.sh; w+="selftest:$t"$'\t'"bash $t"$'\n'; done
  rs=$(cd "$R" && printf '%s' "$w" | capped 60 env EVIDENCE_RESULTS="$C/res.tsv" EVIDENCE_RUN_ID=rid1 bash scripts/run-once.sh resolve-set 2>&1 | grep -c "attested")
  check "run id: eight suites, eight results lines, eight distinct ids, none +unstable" "0 8 8 0" "$RC $lines $uniq $unst"
  check "run id: run-once's own resolve-set attests every line (well-formed, this run, this tree, command matches)" 8 "$rs"
  check "run id: every suite executed exactly once" "01 02 03 04 05 06 07 08 " "$(ranlist)"
}
t_seq() {
  newcase seq
  simple 01 02 03
  commit; er SELFTEST_JOBS=1
  local exp; exp=$(printf '  %-52s ok\n' s01-selftest.sh s02-selftest.sh s03-selftest.sh; echo 'selftests: 3 passed')
  check "SELFTEST_JOBS=1: the output is exactly the sequential shape and stderr is empty" "same 0" "$([ "$(<"$C/out")" == "$exp" ] && echo same || echo differ) $(wc -c < "$C/err" | tr -d ' ')"
  cp "$C/out" "$C/out.seq"; er SELFTEST_JOBS=3
  check "pool of three over the same passing suites: byte-identical output to the sequential one" same "$(cmp -s "$C/out" "$C/out.seq" && echo same || echo differ)"
  newcase seqfail
  suite 01 'exit 0'; suite 02 'echo "FAIL: boom 02"; exit 1'; suite 03 'exit 0'
  commit; er SELFTEST_JOBS=1
  local exp2; exp2=$(printf '  %-52s ok\n  %-52s FAIL\n' s01-selftest.sh s02-selftest.sh; printf 'FAIL: boom 02\nFAIL: boom 02\n')
  check "SELFTEST_JOBS=1 with a failure: stops at the first one, prints its detail, no summary, exit 1" "1 01 02 same" "$RC $(ranlist | sed 's/ $//') $([ "$(<"$C/out")" == "$exp2" ] && echo same || echo differ)"
}
t_fail() {
  newcase fail
  local g='wait_pool stop >/dev/null || exit 3'
  suite 01 'wait_file "$C/started.02" && wait_file "$C/started.03" || exit 3; echo "FAIL: boom 01"; exit 1'
  suite 02 ": > \"\$C/started.02\"; $g; exit 0"
  suite 03 ": > \"\$C/started.03\"; $g; echo \"FAIL: boom 03\"; exit 1"
  suite 04 'exit 0'; suite 05 'exit 0'
  commit; er SELFTEST_JOBS=3
  local o; o=$(<"$C/out")
  check "failure rule: exit 1; the three suites already running finish, the other two never start" "1 01 02 03 " "$RC $(ranlist)"
  check "failure rule: every failure and the passing neighbour are reported, in list order" "$(want 01 02 03) yes yes" "$(names) $(has "$o" 'FAIL: boom 01') $(has "$o" 'FAIL: boom 03')"
  check "failure rule: the verdicts are FAIL, ok, FAIL and the summary counts what never started" "yes" "$(has "$o" "$(printf '  %-52s FAIL' s01-selftest.sh)")"
  check "failure rule: summary" yes "$(has "$o" 'selftests: 2 failed, 1 passed, 2 not started after the first failure')"
}
t_dead() {
  newcase dead
  suite 01 'p=$(wait_pool 0.pid -s) || exit 3; read -r w < "$p"; kill -KILL "$w"; exit 0'
  suite 02 'wait_pool stop >/dev/null || exit 3; exit 0'
  suite 03 'exit 0'
  # Without the scan (mutation dead-worker-scan-removed) the scheduler never learns that worker 1 is gone and waits for it forever:
  # a shorter cap makes that hang a RED in 20 s instead of 90 (a healthy run takes about a second).
  commit; ERCAP=20; er SELFTEST_JOBS=2; ERCAP=90
  local o; o=$(<"$C/out")
  check "dead worker: exit 1, the third suite never started (the stop marker was set for a worker with no verdict)" "1 01 02 " "$RC $(ranlist)"
  check "dead worker: suite 1 is FAIL (no verdict), never ok; suite 2 is ok" "yes yes yes" "$(has "$o" "$(printf '  %-52s FAIL' s01-selftest.sh)") $(has "$o" 'no verdict for scripts/tests/s01-selftest.sh') $(has "$o" "$(printf '  %-52s ok' s02-selftest.sh)")"
  check "dead worker: the guard names it too and the summary counts one failure" "yes yes" "$(has "$o" 'exactly-once guard: no verdict for scripts/tests/s01-selftest.sh') $(has "$o" 'selftests: 1 failed, 1 passed, 1 not started')"
}
# THE WAKE-UP LINE IS NEVER AN IDENTITY (deterministic, no timing luck: the writer pauses longer than the read timeout, which the test shortens
# through POOL_WAKE_T). Worker 17 reports as "17\n"; the scheduler's `read -t` can return the half `1` (rc 142) and the next read the rest `7`.
# The functions are LIFTED from the subject and driven in a scratch shell with worker 7 still RUNNING and worker 17 finished with a verdict.
t_wake() {
  local d="$T/wake"; rm -rf "$d"; mkdir -p "$d"; local drv="$d/drv.sh" fn
  { for fn in pool_ident pool_same pool_live pool_may_signal pool_gone pool_event; do awk -v f="$fn" '$0 ~ "^" f "\\(\\) \\{" { on = 1 } on { print } on && /^}/ { exit }' "$ER_SUBJECT"; done; } > "$d/fns.sh"
  cat >"$drv" <<'DRV'
set -u
D=$1; SECONDS=0
. "$D/fns.sh"
POOL_D=$D; mkfifo "$D/q"; exec 3<>"$D/q"
POOL_NEXT=18; POOL_RUNNING=2; POOL_PID=(); POOL_DONE=(); POOL_T0=(); POOL_WHY=()
k=0; while (( k < 18 )); do POOL_DONE[k]=1; POOL_T0[k]=0; k=$((k+1)); done
unset 'POOL_DONE[7]' 'POOL_DONE[17]'
sleep 60 & POOL_PID[7]=$!                       # 7: running, no verdict
true & POOL_PID[17]=$!; wait "${POOL_PID[17]}"  # 17: finished, with its verdict
printf 'x\tok\n' > "$D/17.verdict"
POOL_WAKE_T=0.2
( printf 1; sleep 0.8; printf '7\n' ) >&3 &
for i in 1 2 3 4 5 6 7; do pool_event; done      # one read returns the half `1` (rc 142), a later one the `7` (the writer pauses 0.8 s, past 0.2 s timeouts)
echo "done7=${POOL_DONE[7]:-no} done17=${POOL_DONE[17]:-no} running=$POOL_RUNNING stop=$([ -e "$D/stop" ] && echo yes || echo no)"
kill -KILL "${POOL_PID[7]}" 2>/dev/null; wait 2>/dev/null
# no-verdict observations: killed by a signal / exited without a verdict / still alive
POOL_DONE=(); POOL_NEXT=3; POOL_RUNNING=3
# a bounded wait on the condition (the worker is reaped), never a fixed sleep standing in for the reap
reaped() { local n=0; while kill -0 "$1" 2>/dev/null; do n=$((n+1)); (( n < 300 )) || { echo "NOT-REAPED $1"; return 1; }; sleep 0.1; done; }
sleep 60 & POOL_PID[0]=$!; kill -KILL "$!"; reaped "${POOL_PID[0]}"
( exit 0 ) & POOL_PID[1]=$!; reaped "${POOL_PID[1]}"
sleep 60 & POOL_PID[2]=$!
POOL_T0[0]=0; POOL_T0[1]=0; POOL_T0[2]=0
pool_gone 0; pool_gone 1; pool_gone 2
kill -KILL "${POOL_PID[2]}" 2>/dev/null
printf 'W0=%s\nW1=%s\nW2=%s\n' "${POOL_WHY[0]}" "${POOL_WHY[1]}" "${POOL_WHY[2]}"
# the wait is validated: 0, text and anything over 1 fall back to one second; a small positive number is honoured.
# The property is WHICH timeout pool_event hands to its read (recorded by a shim over the builtin), not how fast it returned: a loaded machine
# only makes it slower. The elapsed time keeps its LOWER bound only (the wait really happened: a fallback is not a spin).
now_ms() { date +%s%N | cut -c1-13; }
read() { if [[ "${1:-}" == -r && "${2:-}" == -t ]]; then printf '%s\n' "$3" >> "$D/readt.log"; fi; builtin read "$@"; }
for v in 0 abc 5 0.2; do
  POOL_WAKE_T=$v; : > "$D/readt.log"; t0=$(now_ms); pool_event; t1=$(now_ms); echo "T[$v]=$((t1 - t0)) A[$v]=$(head -n1 "$D/readt.log")"
done
unset -f read
unset POOL_WAKE_T
# PID REUSE: worker 3's pid is now held by a stranger with another start identity (the reader is faked): the worker is GONE, nothing is signalled
POOL_DONE=(); POOL_NEXT=4; POOL_RUNNING=1; POOL_PID=(); POOL_ID=()
for k in 0 1 2; do POOL_DONE[k]=1; done
set -m; sleep 60 & POOL_PID[3]=$!; set +m           # its own process group, so a stray group kill would reach it
POOL_T0[3]=0; POOL_ID[3]=orig-identity
pool_ident() { printf 'stranger-identity'; }
POOL_WAKE_T=0.05; pool_event
echo "REUSE done3=${POOL_DONE[3]:-no} stranger_alive=$(kill -0 "${POOL_PID[3]}" 2>/dev/null && echo yes || echo no) why=${POOL_WHY[3]:-}"
pool_ident() { printf 'orig-identity'; }                # the same identity: an alive worker stays alive
POOL_DONE=(); for k in 0 1 2; do POOL_DONE[k]=1; done; POOL_RUNNING=1; pool_event
echo "SAME done3=${POOL_DONE[3]:-no}"
kill -KILL "${POOL_PID[3]}" 2>/dev/null; wait 2>/dev/null
DRV
  local o; o=$(cd "$d" && capped 60 bash "$drv" "$d" 2>&1); 
  check "wake-up: a split read (1 then 7) never marks the RUNNING worker 7 finished; worker 17 (verdict) is; no stop marker" "done7=no done17=1 running=1 stop=no" "$(printf '%s\n' "$o" | grep '^done7=')"
  check "no verdict: a worker killed by a signal says the signal and its wait status" "yes yes yes" "$(has "$o" 'W0=pid ') $(has "$o" 'wait status: 137') $(has "$o" 'signal observed: KILL')"
  check "no verdict: a worker that merely exited says no signal was observed (never 'killed')" "yes yes" "$(has "$o" 'still alive: no, wait status: 0, no signal observed') $(has "$o" 'ran ')"
  check "no verdict: a worker still alive says so and claims no signal" "yes yes" "$(has "$o" 'W2=pid') $(has "$o" 'still alive: yes, wait status: not reaped, no signal observed')"
  check "no verdict: the message never says 'killed' without a signal" "0" "$(printf '%s\n' "$o" | grep '^W1=' | grep -c killed)"
  ms() { printf '%s\n' "$o" | sed -n "s/^T\\[$1\\]=\\([0-9]*\\) .*/\\1/p"; }
  at() { printf '%s\n' "$o" | sed -n "s/^T\\[$1\\]=[0-9]* A\\[$1\\]=//p"; }
  check "wake wait: POOL_WAKE_T=0, abc and 5 hand the read one second (not a spin); 0.2 is honoured" "1 1 1 0.2" "$(at 0) $(at abc) $(at 5) $(at 0.2)"
  check "wake wait: the one-second fallbacks really waited (lower bound only; no upper bound on speed)" "yes yes yes" "$([ "$(ms 0)" -ge 800 ] && echo yes || echo no) $([ "$(ms abc)" -ge 800 ] && echo yes || echo no) $([ "$(ms 5)" -ge 800 ] && echo yes || echo no)"
  check "pid reuse: a pid held by another start identity is GONE and the stranger is NOT signalled" "done3=1 stranger_alive=yes" "$(printf '%s\n' "$o" | sed -n 's/^REUSE \(done3=[^ ]* stranger_alive=[^ ]*\).*/\1/p')"
  check "pid reuse: the no-verdict text says the pid is held by another process" "yes" "$(has "$o" 'the pid is now held by another process')"
  check "pid reuse: the SAME identity keeps an alive worker alive" "SAME done3=no" "$(printf '%s\n' "$o" | grep '^SAME')"
}
t_outgone() {
  newcase outgone
  suite 01 'p=$(wait_pool 0.out) || exit 3; rm -f "$p"; exit 0'
  suite 02 'exit 0'
  commit; er SELFTEST_JOBS=2
  local o; o=$(<"$C/out")
  check "output files gone: a verdict whose output vanished is FAIL, never ok; exit 1" "1 yes yes" "$RC $(has "$o" "$(printf '  %-52s FAIL' s01-selftest.sh)") $(has "$o" 'output files of scripts/tests/s01-selftest.sh are gone')"
}
# tamper MODE CODE: suite 2 waits until suite 1's line has been replayed, then damages the pool's records
t_guard_one() { # NAME TAMPER-COMMAND EXPECTED-TEXT
  newcase "$1"
  suite 01 'exit 0'
  suite 02 "n=0; until grep -q 's01-selftest.sh .* ok' \"\$C/out\" 2>/dev/null; do n=\$((n+1)); [ \$n -le 500 ] || exit 3; sleep 0.02; done; $2; exit 0"
  commit; er SELFTEST_JOBS=2
  check "exactly-once guard ($1): the step fails (exit 1) naming the difference" "1 yes" "$RC $(has "$(<"$C/out")" "$3")"
}
t_guard_missing() { t_guard_one guard-missing 'rm -f "$TD"/st.*/0.verdict' 'exactly-once guard: no verdict for scripts/tests/s01-selftest.sh'; }
t_guard_dup() { t_guard_one guard-dup 'echo extra >> "$TD"/st.*/0.verdict' 'exactly-once guard: scripts/tests/s01-selftest.sh has 2 verdict records'; }
t_guard_extra() { t_guard_one guard-extra 'p=$(wait_pool q -p) || exit 3; : > "${p%/q}/9.verdict"' 'exactly-once guard: unexpected record 9.verdict'; }
# The branch "a suite never started and no failure stopped the pool" cannot be reached through a whole run without a race (the
# scheduler only stops launching because of the marker), so the real pool_guard, cut out of the script under test, is called
# on a prepared directory: one launched suite with its verdict, one never started; first without the stop marker, then with it.
t_guard_never() {
  newcase gnever
  local fn out1 out2
  fn=$(awk '/^pool_guard\(\) \{/ { f = 1 } f { print } f && /^}$/ { exit }' "$ER_SUBJECT")
  mkdir -p "$C/pd"; printf 'scripts/a.sh\tok\n' > "$C/pd/0.verdict"
  out1=$(bash -c "$fn"$'\n''set -u; SUITES=(scripts/a.sh scripts/b.sh); POOL_START=([0]=1); POOL_D=$1; pool_guard; echo "rc=$?"' _ "$C/pd" 2>&1)
  : > "$C/pd/stop"
  out2=$(bash -c "$fn"$'\n''set -u; SUITES=(scripts/a.sh scripts/b.sh); POOL_START=([0]=1); POOL_D=$1; pool_guard; echo "rc=$?"' _ "$C/pd" 2>&1)
  check "guard: a suite that never started while no failure stopped the pool is named, and the guard returns 1" "yes yes" "$(has "$out1" 'exactly-once guard: scripts/b.sh never started and no failure stopped the pool') $(has "$out1" 'rc=1')"
  check "guard (control): the same directory WITH the stop marker is clean (rc 0, nothing printed)" "rc=0" "$out2"
}
# ---- signals. The recorder runs in the background in a process group of its own (job control for this one command, or a
# background command of a script starts with INT ignored and the recorder could not trap it); the perl helper also resets INT and
# TERM to SIG_DFL before the exec, because a caller that ignores SIGINT (an xargs / background run, a tool shell) hands that
# disposition down, and a signal ignored on entry cannot be trapped again by a non-interactive bash (see t_sigign); the case waits for each handshake
# file, sends ONE signal to the recorder alone, and waits (bounded; a hang is a verdict, "hung") for it to leave.
sigrun() { # SIGNAL HANDSHAKE-FILE...: SRC = the recorder's exit status, or hung
  local sig=$1 rp n f
  shift
  set -m
  ( cd "$R" && exec perl -e '$SIG{INT} = $SIG{TERM} = $SIG{HUP} = "DEFAULT"; alarm shift; exec @ARGV' 90 env -u EVIDENCE_RUN_ID -u EVIDENCE_RESULTS SELFTEST_JOBS=2 bash scripts/evidence-record.sh --run selftests ) </dev/null >"$C/out" 2>"$C/err" &
  rp=$!; LIVE="$LIVE $rp"
  set +m
  for f in "$@"; do n=0; while [ ! -e "$C/$f" ]; do n=$((n+1)); [ $n -le 500 ] || break; sleep 0.02; done; done
  kill -"$sig" "$rp" 2>/dev/null
  SRC=""; n=0
  while alive "$rp"; do n=$((n+1)); [ $n -le 750 ] || { kill -KILL "$rp" 2>/dev/null; SRC=hung; break; }; sleep 0.02; done
  wait "$rp" 2>/dev/null; n=$?; [ -n "$SRC" ] || SRC=$n
}
leftpids() { # PIDFILE...: the names of those whose process is still alive (a missing file counts: it means the suite never started)
  local f i left=""
  for f in "$@"; do
    if [ -s "$C/$f" ]; then read -r i < "$C/$f"; LIVE="$LIVE $i"; if alive "$i"; then left="$left $f"; fi; else left="$left $f(missing)"; fi
  done
  printf '%s' "${left# }"
}
stubborn() { suite "$1" "trap \"\" TERM; echo \$\$ > \"\$C/pid.$1\"; sleep 300 & echo \$! > \"\$C/cpid.$1\"; : > \"\$C/started.$1\"; wait"; }
t_signals() {
  local s sig code o left dir
  for s in INT:130 TERM:143 HUP:129; do
    sig=${s%%:*}; code=${s#*:}
    GRACE_STEPS=10; newcase "sig$sig"; GRACE_STEPS=""
    stubborn 01; stubborn 02; simple 03
    commit
    sigrun "$sig" started.01 started.02
    o=$(<"$C/out"); left=$(leftpids pid.01 cpid.01 pid.02 cpid.02); dir=$(ls -d "$TD"/st.* 2>/dev/null | wc -l | tr -d ' ')
    check "$sig: the recorder exits $code (two suites that ignore TERM), no suite and no grandchild is left" "$code none" "$SRC ${left:-none}"
    check "$sig: the pool's directory is removed" 0 "$dir"
    check "$sig: the summary says it was interrupted, counts the two stopped and the one not started, and no stopped suite is reported as a result" "yes no" "$(has "$o" "selftests: interrupted by $sig: 0 failed, 0 passed, 2 stopped mid-run, 1 not started") $(has "$o" 'no verdict')"
    [ "$SRC" != hung ] || break # every further signal would hang the same way: one verdict is enough
  done
}
# the grace: the suite's TERM handler needs two seconds (a stand-in for the cache wrapper's own shutdown, which needs up to 6 s by its own bound, 4.4 s measured worst case, hence the 7 s grace);
# the recorder must wait for it, not KILL it after one second. The handler writes `cleaned` as its last act.
t_grace() {
  newcase grace
  suite 01 'trap '"'"'sleep 2; : > "$C/cleaned"; exit 0'"'"' TERM; echo $$ > "$C/pid.01"; sleep 300 & echo $! > "$C/cpid.01"; : > "$C/started.01"; wait'
  suite 02 'echo $$ > "$C/pid.02"; sleep 300 & echo $! > "$C/cpid.02"; : > "$C/started.02"; wait'
  commit
  sigrun INT started.01 started.02
  local left; left=$(leftpids pid.01 cpid.01 pid.02 cpid.02)
  check "grace: INT: exit 130 and the suite's own TERM handler ran to its end (cleaned), nothing left" "130 yes none" "$SRC $([ -e "$C/cleaned" ] && echo yes || echo no) ${left:-none}"
}
# the same INT scenario from a parent that IGNORES SIGINT (the pre-push guard's xargs / background run does): the recorder must still
# take the INT. `trap '' INT` in the subshell makes the ignore inherited by everything below it, as perl's IGNORE would.
t_sigign() {
  newcase sigign
  stubborn 01; stubborn 02; simple 03
  commit
  local res left o
  res=$( trap '' INT; sigrun INT started.01 started.02; echo "$SRC" )
  o=$(<"$C/out"); left=$(leftpids pid.01 cpid.01 pid.02 cpid.02)
  check "sigign: INT to a recorder started under a caller that ignores SIGINT: exit 130, no suite and no grandchild is left" "130 none" "${res##*$'\n'} ${left:-none}"
  check "sigign: the summary says it was interrupted by INT" "yes" "$(has "$o" 'selftests: interrupted by INT')"
}
t_tmpdir() {
  newcase tmpdir
  local i
  for i in 01 02; do
    suite $i "o=\$(printf '%s' \"\$TMPDIR\"); echo \"\$o\" > \"\$C/tmp.$i\"; bad=ok
n=\$(ls -A \"\$TMPDIR\" | grep -vc '^run-once\\.'); [ \"\$n\" -eq 0 ] || bad=\"dirty-at-start:\$n\"
: > \"\$TMPDIR/mine.$i\"; : > \"\$C/made.$i\"
wait_file \"\$C/made.01\" && wait_file \"\$C/made.02\" || bad=serial
n=\$(ls -A \"\$TMPDIR\" | grep -v '^run-once\\.' | tr '\\n' ' ')
[ \"\$n\" = 'mine.$i ' ] || bad=\"foreign-at-end:\$n\"
echo \"\$bad\" > \"\$C/res.$i\"; [ \"\$bad\" = ok ]"
  done
  commit; er SELFTEST_JOBS=2
  local d1 d2 pre
  read -r d1 < "$C/tmp.01"; read -r d2 < "$C/tmp.02"; if [[ "$d1" == "$TD"/st.* ]]; then pre=yes; else pre=no; fi
  check "private temp roots: two concurrent suites each start with an empty root and end with only their own file" "0 ok ok" "$RC $(fileone "$C/res.01") $(fileone "$C/res.02")"
  check "private temp roots: the roots differ per worker, live under the pool directory, and are gone after the step" "differ yes 0" "$([ "$d1" != "$d2" ] && echo differ || echo same) $pre $(ls -d "$TD"/st.* 2>/dev/null | wc -l | tr -d ' ')"
}
fileone() { local v=none; [ -f "$1" ] && read -r v < "$1"; printf '%s' "$v"; }
t_jobs_invalid() {
  local v k=0
  newcase jobsbad
  simple 01 02; commit
  for v in 0 abc -1 01 99999 '1 2' '2.5'; do
    : > "$C/ran"; er SELFTEST_JOBS="$v"
    check "SELFTEST_JOBS='$v': exit 2 before any suite runs, the message names the variable" "2 0 yes" "$RC $(wc -l < "$C/ran" | tr -d ' ') $(has "$(<"$C/err")" "SELFTEST_JOBS='$v' is not valid")"
    k=$((k+1))
  done
  : > "$C/ran"; er SELFTEST_JOBS=
  check "SELFTEST_JOBS empty means the default: runs both suites" "0 01 02 " "$RC $(ranlist)"
}
t_cpu_pin() {
  local blk_er blk_lint fn v
  blk() { awk '/jobs=\$\(getconf _NPROCESSORS_ONLN/ { f = 1 } f { print } f && /^    fi$/ { exit }' "$1"; }
  blk_er=$(blk "$ER_SUBJECT"); blk_lint=$(blk "$LINT")
  check "cpu: the recorder's CPU arithmetic is the block of lint-parallel.sh's pick_jobs, byte for byte (and not empty)" "same 11" "$([ "$blk_er" == "$blk_lint" ] && echo same || echo differ) $(printf '%s\n' "$blk_lint" | wc -l | tr -d ' ')"
  fn=$(awk '/^cpu_jobs\(\) \{/ { f = 1 } f { print } f && /^}$/ { exit }' "$ER_SUBJECT")
  v=$(bash -c "$fn"$'\n'"cpu_jobs")
  case $v in '' | *[!0-9]*) v=bad ;; *) if [ "$v" -ge 1 ] && [ "$v" -le 4 ]; then v=ok; else v=bad; fi ;; esac
  check "cpu: cpu_jobs prints an integer between 1 and 4" ok "$v"
}
# ---- run-once.sh under concurrent callers ----
ro_repo() { # NAME: a committed scratch repo holding the run-once.sh under test
  newcase "$1"; echo one > "$R/tracked.txt"; commit
}
t_optlocks() {
  ro_repo optlocks
  local a b
  touch -t 202001010000 "$R/tracked.txt" # same content, new stat data: the next index-reading git command wants to refresh and write the index
  a=$(cksum < "$R/.git/index"); git -C "$R" status --porcelain >/dev/null 2>&1; b=$(cksum < "$R/.git/index")
  check "optional locks (control): a plain git status DOES rewrite a stat-dirty index here (the stimulus works)" differ "$([ "$a" == "$b" ] && echo same || echo differ)"
  touch -t 202001020000 "$R/tracked.txt"
  a=$(cksum < "$R/.git/index")
  ( cd "$R" && capped 60 env EVIDENCE_RESULTS="$C/res.tsv" EVIDENCE_RUN_ID=r1 bash scripts/run-once.sh --quiet idx -- true ) </dev/null >/dev/null 2>&1; local rc=$?
  b=$(cksum < "$R/.git/index")
  check "optional locks: a recorded run-once run measures the tree twice and never writes .git/index" "0 same" "$rc $([ "$a" == "$b" ] && echo same || echo differ)"
}
t_concurrent_runonce() {
  ro_repo conc
  printf '#!/usr/bin/env bash\n. "%s/lib.sh"\n: > "$C/in.$1"\nn=0; until [ "$(ls "$C" | grep -c "^in\\.")" -ge 6 ]; do n=$((n+1)); [ $n -le 500 ] || exit 3; sleep 0.02; done\n' "$C" > "$R/gate.sh"
  ( cd "$R" && git add gate.sh && git commit -qm gate ) >/dev/null 2>&1
  local i pids="" bad=0 locks=0 p
  for i in 1 2 3 4 5 6; do
    ( cd "$R" && capped 90 env EVIDENCE_RESULTS="$C/res.tsv" EVIDENCE_RUN_ID=r2 bash scripts/run-once.sh --quiet "g$i" -- bash gate.sh "$i" ) </dev/null >"$C/o.$i" 2>"$C/e.$i" &
    pids="$pids $!"
  done
  for p in $pids; do wait "$p" || bad=$((bad+1)); done
  for i in 1 2 3 4 5 6; do if grep -q 'index.lock' "$C/e.$i" "$C/o.$i" 2>/dev/null; then locks=$((locks+1)); fi; done
  check "concurrent run-once: six overlapping invocations on one repository all exit 0, none mentions index.lock" "0 0" "$bad $locks"
  check "concurrent run-once: six well-formed lines (14 columns), none +unstable, no lock left" "6 6 0 no" "$(wc -l < "$C/res.tsv" | tr -d ' ') $(awk -F'\t' 'NF == 14 && $1 == "v3"' "$C/res.tsv" | wc -l | tr -d ' ') $(grep -c '+unstable' "$C/res.tsv") $([ -e "$R/.git/index.lock" ] && echo yes || echo no)"
}
t_reclen() {
  ro_repo reclen
  printf '#!/usr/bin/env bash\necho x >> "%s/side"\n' "$C" > "$R/gate.sh"
  local long short rc1 rc2 e1
  long=$(printf '%3100s' '' | tr ' ' 'a'); short=$(printf '%100s' '' | tr ' ' 'a')
  ( cd "$R" && capped 60 env EVIDENCE_RESULTS="$C/res.tsv" EVIDENCE_RUN_ID=r3 bash scripts/run-once.sh --quiet "$long" -- bash gate.sh ) </dev/null >/dev/null 2>"$C/err"; rc1=$?
  e1=$(<"$C/err")
  check "record length: an id too long for one append is refused (exit 2) BEFORE the gate runs" "2 no yes" "$rc1 $([ -e "$C/side" ] && echo yes || echo no) $(has "$e1" 'one record would not be a single append')"
  ( cd "$R" && capped 60 env EVIDENCE_RESULTS="$C/res.tsv" EVIDENCE_RUN_ID=r3 bash scripts/run-once.sh --quiet "$short" -- bash gate.sh ) </dev/null >/dev/null 2>&1; rc2=$?
  check "record length (control): a 100-character id runs and records one line" "0 yes 1" "$rc2 $([ -e "$C/side" ] && echo yes || echo no) $(wc -l < "$C/res.tsv" | tr -d ' ')"
}
t_cache_collide() {
  ro_repo cachecol
  echo a > "$R/fa"; echo b > "$R/fb"
  printf '#!/usr/bin/env bash\n: > "%s/in.$1"\nn=0; until [ -e "%s/in.na" ] && [ -e "%s/in.nb" ]; do n=$((n+1)); [ $n -le 500 ] || exit 3; sleep 0.02; done\necho "ran $1"\n' "$C" "$C" "$C" > "$R/gate.sh"
  ( cd "$R" && git add fa fb gate.sh && git commit -qm in ) >/dev/null 2>&1
  local pa pb ra rb entries
  wrapped() { ( cd "$R" && capped 90 env GATE_CACHE=on bash scripts/gate-run-cached.sh --name "$1" --inputs gate.sh --inputs "$2" -- bash gate.sh "$1" ) </dev/null >"$C/w.$1" 2>"$C/we.$1" & }
  wrapped na fa; pa=$!; wrapped nb fb; pb=$!
  wait "$pa"; ra=$?; wait "$pb"; rb=$?
  entries=$(find "$C/xdg" -type f -name '[0-9a-f]*' | wc -l | tr -d ' ')
  check "cache collision: two wrapper runs of DIFFERENT suites held open at once both pass and store one entry each" "0 0 2" "$ra $rb $entries"
  rm -f "$C/in.na" "$C/in.nb"; : > "$C/in.na"; : > "$C/in.nb"
  wrapped na fa; pa=$!; wrapped nb fb; pb=$!
  wait "$pa"; ra=$?; wait "$pb"; rb=$?
  check "cache collision: and each is then served from its own entry (two HITs)" "0 0 yes yes" "$ra $rb $(has "$(<"$C/w.na")" 'gate-cache: HIT') $(has "$(<"$C/w.nb")" 'gate-cache: HIT')"
}

CASE_LIST="t_wake t_order t_bound t_once_and_runid t_seq t_fail t_dead t_outgone t_guard_missing t_guard_dup t_guard_extra t_guard_never t_signals t_sigign t_grace t_tmpdir t_jobs_invalid t_cpu_pin t_optlocks t_concurrent_runonce t_reclen t_cache_collide"
run_cases() {
  local c n
  for c in $CASE_LIST; do
    n=${c#t_}
    if [ -n "${POOL_ONLY:-}" ]; then case " $POOL_ONLY " in *" $n "*) ;; *) continue ;; esac; fi
    "$c"
  done
  printf '%s cases, %s failed, 0 skipped\n' "$CASES" "$FAILED"
  [ "$FAILED" -eq 0 ]
}

# id@@file(er|ro)@@marker or sub:<text>@@replacement line@@cases
MUTATIONS='pool-ignores-the-job-limit@@er@@poolbound@@    if false; then pool_event; pool_flush 0; continue; fi@@bound
output-skips-an-unfinished-suite@@er@@poolorder@@    if [[ -n "${POOL_START[k]:-}" ]]; then [[ -n "${POOL_DONE[k]:-}" ]] || { POOL_CURSOR=$((k+1)); continue; }@@order
dead-worker-counted-as-pass@@er@@poolnoverdict@@      *) echo "ok"; POOL_N=$((POOL_N+1)) ;;@@dead
vanished-output-counted-as-pass@@er@@poolgone@@        else echo "ok"; POOL_N=$((POOL_N+1)); fi ;;@@outgone
exactly-once-guard-removed@@er@@poolguard@@  guard_bad=0@@guard_missing guard_dup guard_extra
failure-exit-status-lost@@er@@poolfailcount@@          case $kind in ok) POOL_N=$((POOL_N+1)) ;; cached) POOL_N=$((POOL_N+1)); POOL_NC=$((POOL_NC+1)) ;; *) : ;; esac@@fail
suites-start-after-a-failure@@er@@poolstop@@    :@@fail
shutdown-sends-no-term@@er@@poolterm@@    :@@grace
shutdown-sends-no-kill@@er@@poolkill@@    :@@signals
grace-too-short@@er@@poolgrace@@POOL_GRACE=5@@grace
shutdown-inside-trap@@er@@trapint@@  trap "pool_halt; exit 130" INT@@signals
unbounded-wait-in-shutdown@@er@@poolbounded@@  while pool_alive; do@@signals
signal-unchecked-by-the-scheduler@@er@@poolsigcheck@@    :@@signals
dead-worker-scan-removed@@er@@poolscan@@    if false; then@@dead
wake-line-trusted-as-identity@@er@@poolwake@@  if read -r -t "${POOL_WAKE_T:-1}" line <&3 2>/dev/null; then case $line in ""|*[!0-9]*) ;; *) if (( line < POOL_NEXT )) && [[ -z "${POOL_DONE[line]:-}" ]]; then pool_gone "$line"; fi ;; esac; fi@@wake
wait-status-dropped@@er@@poolwait@@      st=0@@wake
reused-pid-trusted-alive@@er@@poolidlive@@  kill -0 "${POOL_PID[$1]}" 2>/dev/null@@wake
reused-pid-signalled@@er@@poolidsignal@@  return 0@@wake
guard-never-started-branch-removed@@er@@poolneverstarted@@    elif false; then :@@guard_never
workers-share-tmpdir@@er@@pooltmp@@    :@@tmpdir
invalid-jobs-accepted@@er@@badjobs@@  else :; fi@@jobs_invalid
jobs-dropped-by-the-clean-start@@er@@keep@@ALLOW_EXTRA=(GATE_CACHE GATE_CACHE_DIR)@@bound
cpu-copy-drifted-from-lint-parallel@@er@@sub:[ "$jobs" -le 4 ] || jobs=4@@    [ "$jobs" -le 8 ] || jobs=8@@cpu_pin
optional-locks-removed@@ro@@optlocks@@g() { GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME=/dev/null/none git "$@"; }@@optlocks
record-length-guard-removed@@ro@@reclen@@  if false; then@@reclen'

mutate_line() { # file marker-or-sub:text replacement: replace the first line carrying the marker (or the text) with the replacement
  REPL=$3 KEY=$2 awk '
    BEGIN { sub_mode = (substr(ENVIRON["KEY"], 1, 4) == "sub:"); key = sub_mode ? substr(ENVIRON["KEY"], 5) : "# MUT:" ENVIRON["KEY"] }
    !done && ((sub_mode && index($0, key)) || (!sub_mode && index($0, key) && $0 ~ (key "( |$)"))) { print ENVIRON["REPL"]; done = 1; next }
    { print }' "$1" > "$1.m" && mv "$1.m" "$1"
}
run_mutations() {
  local line id file mark repl cases d out rc red=0 bad=0 envname
  mkdir -p "$T/mut"
  . "$(dirname "${BASH_SOURCE[0]}")/../mutant-shard.sh"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    id=${line%%@@*}; line=${line#*@@}; file=${line%%@@*}; line=${line#*@@}; mark=${line%%@@*}; line=${line#*@@}; repl=${line%%@@*}; cases=${line#*@@}
    mutant_shard_take "$id" || continue # MUTANT_SHARD=i/n (scripts/mutant-shard.sh)
    [ -z "${POOL_MUT_ONLY:-}" ] || case " $POOL_MUT_ONLY " in *" $id "*) ;; *) continue ;; esac # POOL_MUT_ONLY="id id": just those mutants
    d="$T/mut/$id"; mkdir -p "$d"
    if [ "$file" = er ]; then cp "$ER_SUBJECT" "$d/subject.sh"; envname=POOL_ER_SUBJECT; else cp "$RO_SUBJECT" "$d/subject.sh"; envname=POOL_RO_SUBJECT; fi
    mutate_line "$d/subject.sh" "$mark" "$repl"
    if { [ "$file" = er ] && cmp -s "$ER_SUBJECT" "$d/subject.sh"; } || { [ "$file" = ro ] && cmp -s "$RO_SUBJECT" "$d/subject.sh"; }; then
      printf 'ERROR %-38s mutation did not change the script (marker missing?)\n' "$id"; bad=$((bad + 1)); continue; fi
    if ! /bin/bash -n "$d/subject.sh" 2>"$d/syntax"; then printf 'ERROR %-38s mutant does not parse: %s\n' "$id" "$(head -1 "$d/syntax")"; bad=$((bad + 1)); continue; fi
    out=$(env "$envname=$d/subject.sh" POOL_ONLY="$cases" bash "$SELF" 2>&1 </dev/null); rc=$?
    if [ "$rc" -eq 1 ]; then printf 'RED   %-38s %s\n' "$id" "$(printf '%s\n' "$out" | grep '^  FAIL' | head -1 | cut -c1-150)"; red=$((red + 1))
     echo "MUTATION-RED: $id"
    else printf 'GREEN %-38s case(s) [%s] still pass (exit %s): that condition is unguarded\n' "$id" "$cases" "$rc"; bad=$((bad + 1)); fi
  done <<EOF
$MUTATIONS
EOF
  printf '%s RED with green controls, %s not RED\n' "$red" "$bad"
  [ "$bad" -eq 0 ]
}

if [ -n "${MUT_INNER:-}" ] && [ "${1:-}" = "--mutations" ]; then # default-run mutation: ONE mutant (POOL_MUT_ONLY), only its killing case, control first
  POOL_ONLY=jobs_invalid run_cases >/dev/null || { echo "baseline: the killing case fails on the unmutated script" >&2; exit 2; }
  run_mutations
  exit $?
fi
if [ "${1:-}" = "--mutations" ]; then
  # the control: the unmutated copies, placed the same way, must pass every guarding case first
  all=$(awk -F'@@' 'NF { printf "%s ", $NF }' <<<"$MUTATIONS")
  POOL_ONLY="$all" run_cases >/dev/null || { echo "baseline: the guarding cases fail on the unmutated scripts" >&2; POOL_ONLY="$all" run_cases | grep '^  FAIL' >&2; exit 2; }
  run_mutations
  exit $?
fi
# default run: prove ONE mutation (the cheapest killer: invalid-jobs-accepted -> case jobs_invalid); MUT_INNER stops the inner run recursing
if [ -z "${MUT_INNER:-}" ] && [ -z "${POOL_ONLY:-}" ]; then MUT_INNER=1 POOL_MUT_ONLY=invalid-jobs-accepted bash "$SELF" --mutations </dev/null || { echo "FAIL: default-run mutation invalid-jobs-accepted not caught"; exit 1; }; fi
run_cases
