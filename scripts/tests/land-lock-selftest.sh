#!/usr/bin/env bash
# land-lock-selftest.sh -- scripts/land-lock.sh admits ONE landing at a time per host. Cases: (1) two contenders serialize (their
# critical sections never overlap); (2) a dead holder's lock is reclaimed; (3) the command's exit status passes through; (4) the lock
# is released on INT and on TERM; (5) the held time is reported; (6) a live holder past LAND_LOCK_STALE_MIN is warned about and NOT
# stolen. Mutations of a copy must go RED: (7) no noclobber -> the two contenders overlap; (8) no dead-holder reclaim -> the waiter
# hangs (bounded by a test timeout); (9) a contender that steals a live lock after the stale time. PREFLIGHT cases, event-based, in a
# fixture clone with a stub guard and stub run-suite (10) a stale suite is refused BEFORE the lock (exit 3, lock never taken, no log line);
# (11) --refresh runs it OUTSIDE the lock, then lands; (12) a red master is refused before the lock, PREPUSH_RED_MASTER=fix passes;
# (13) master moving between the preflight and the acquire: release, refresh outside, retry; without --refresh: release and refuse;
# (14) one log line per acquisition (start, wait, hold, outcome); (15) the REAL guard's --list-stale / --red-only (read-only; verdicts
# untouched); mutations: no preflight -> the stale case acquires (RED); the guard's stamp test removed -> nothing listed (RED). LAND_LOCK=<file> swaps the subject. Needs bash 3.2+, no GNU timeout.
# PERF (owner-authorized, speed only): the sections (A 1-9, B1/B2 10-14, C 16, D 17, E 18, F 19, G 15, H 20) are independent and run as concurrent
# background jobs; case 15's real-guard calls run concurrently, each once. No bound, sleep or case changed.
# Why: the 2026-12-14 livelock of ~10 agents pushing from one host (notes/cycles/2026-12-14-landing-throughput.md).
# provenance: candidate; ttl: 2027-03-14; pinning: true
# Exit: 0 all cases ok - 1 a case failed - 2 cannot run.
set -uo pipefail
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
# Cases 1-9 below test the lock alone; the landing PREFLIGHT (merge, guard, refresh) is off for them and on, in a fixture repo, for cases 10+.
export LAND_LOCK_PREFLIGHT=off
unset PREPUSH_RED_MASTER   # a fix-forward landing exports it; cases 12/15 must see the red master refused unless they set it themselves
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in the fixture clones (race-classes-selftest GITMAINT)
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
subject="${LAND_LOCK:-$root/scripts/land-lock.sh}"
[[ -f "$subject" ]] || { echo "FAIL: missing $subject" >&2; exit 2; }
T="$(mktemp -d "${TMPDIR:-/tmp}/land-lock-selftest.XXXXXX")" || exit 2
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$T"' EXIT
set -m   # background jobs keep SIGINT (a non-interactive shell would start them ignoring it)
CASES=0; FAILED=0
check() { CASES=$((CASES + 1)); if [[ "$2" == "$3" ]]; then printf '  ok   %-66s %s\n' "$1" "$3"; else printf '  FAIL %-66s expected=%s actual=%s\n' "$1" "$2" "$3" >&2; FAILED=$((FAILED + 1)); fi; }

# bounded SECS cmd... : run, kill after SECS; rc 124 on timeout
bounded() {
  local secs=$1; shift
  "$@" & local pid=$!
  ( sleep "$secs"; kill "$pid" 2>/dev/null ) >/dev/null 2>&1 & local wd=$!
  wait "$pid" 2>/dev/null; local rc=$?
  if kill -0 "$wd" 2>/dev/null; then kill "$wd" 2>/dev/null; wait "$wd" 2>/dev/null; else rc=124; fi
  return "$rc"
}

# critical section: write begin, sleep, write end to $1 (the log).
section() { echo "begin $$" >> "$1"; sleep 1; echo "end $$" >> "$1"; }
export -f section

# overlap_of SUBJECT : two contenders race for one lock; prints "serial" or "overlap"
overlap_of() {
  local s=$1 d; d=$(mktemp -d "$T/ov.XXXXXX"); : > "$d/log"
  for _ in 1 2 3; do LAND_LOCK_DIR=$d LAND_LOCK_POLL=1 bash "$s" bash -c 'section "$0"' "$d/log" 2>/dev/null & done
  wait
  # serial iff the log alternates begin,end,begin,end,...
  awk '{ if (NR%2==1 && $1!="begin") bad=1; if (NR%2==0 && $1!="end") bad=1 } END { print (bad || NR!=6) ? "overlap" : "serial" }' "$d/log"
}

# dead_holder_of SUBJECT : lock file names a dead pid; the contender must still run. prints "reclaimed" or "hung"
dead_holder_of() {
  local s=$1 d; d=$(mktemp -d "$T/dh.XXXXXX")
  sleep 0 & local dead=$!; wait "$dead" 2>/dev/null
  echo "$dead $(date +%s) ghost" > "$d/land.lock"
  LAND_LOCK_DIR=$d LAND_LOCK_POLL=1 bounded 8 bash "$s" true >/dev/null 2>&1 && echo reclaimed || echo hung
}

LL() { LAND_LOCK_DIR="$T/main" LAND_LOCK_POLL=1 bash "$subject" "$@"; }
mkdir -p "$T/main"

mut() { sed "$1" "$subject" > "$MUT"; cmp -s "$subject" "$MUT" && echo "FAIL: mutation '$1' did not change the subject" >&2 && FAILED=$((FAILED + 1)); }

sec_A() {
  MUT="$T/mut.A.sh"
check "two contenders serialize (3 racers, no overlap)" serial "$(overlap_of "$subject")"
check "a dead holder is reclaimed" reclaimed "$(dead_holder_of "$subject")"

LL bash -c 'exit 7' >/dev/null 2>&1; check "exit status passes through (7)" 7 "$?"
LL true >/dev/null 2>&1; check "exit status passes through (0)" 0 "$?"

for sig in INT TERM; do
  # perl resets INT to default first: a caller that runs this suite with SIGINT ignored (a backgrounded or guard-run shell) would
  # otherwise hand the subject an ignored INT, and the INT case would see exit 0 instead of 130
  LAND_LOCK_DIR="$T/main" perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV' bash "$subject" sleep 30 >/dev/null 2> "$T/sig.$sig.err" & pid=$!
  # wait for the "acquired" event, printed AFTER the INT/TERM traps are installed (the lock file appears earlier: a signal
  # sent in between hits the default disposition and the case flakes under load)
  n=0; while ! grep -q 'land-lock: acquired' "$T/sig.$sig.err" 2>/dev/null && [[ $n -lt 300 ]]; do sleep 0.1; n=$((n + 1)); done
  held=no; [[ -f "$T/main/land.lock" ]] && held=yes
  kill -"$sig" "$pid"; wait "$pid" 2>/dev/null; rc=$?
  [[ -f "$T/main/land.lock" ]] && left=yes || left=no
  check "lock is held while the command runs ($sig run)" yes "$held"
  check "lock is released on $sig" no "$left"
  want=130; [[ $sig == TERM ]] && want=143
  check "$sig exit status" "$want" "$rc"
done

LL sleep 2 >/dev/null 2> "$T/held.err"
n=$(sed -n 's/.*released; held \([0-9]*\)s.*/\1/p' "$T/held.err")
check "held time is reported (>= 2 s)" yes "$([[ -n "$n" && "$n" -ge 2 ]] && echo yes || echo no)"

# live holder, old timestamp: warn after STALE_MIN, never steal. Event-based (no timeout verdict, so no race between a test
# timer and other signals): the holder is a live sleep; the contender runs `touch stole` (a marker it writes only if it acquired).
# We wait for the WARNING event, give it two more polls, then assert at that check point that the lock still names the holder,
# the contender is still waiting and wrote no marker; only then stop the contender explicitly.
stale_verdict() {
  local subj=$1 d n=0 live cp owner
  d="$(mktemp -d "$T/stv.XXXXXX")"; sleep 30 & live=$!
  echo "$live $(( $(date +%s) - 3600 )) oldjob" > "$d/land.lock"
  LAND_LOCK_DIR="$d" LAND_LOCK_STALE_MIN=1 LAND_LOCK_POLL=1 bash "$subj" touch "$d/stole" >/dev/null 2> "$d/err" & cp=$!
  while ! grep -q 'WARNING holder' "$d/err" 2>/dev/null && [[ $n -lt 600 ]]; do sleep 0.1; n=$((n + 1)); done
  sleep 3   # past the warning: the contender polls again at least twice
  owner=$(cat "$d/land.lock" 2>/dev/null || true)
  if grep -q 'WARNING holder' "$d/err"; then echo warned > "$d/w"; fi
  if [[ -e "$d/stole" ]]; then echo stolen > "$d/v"
  elif ! kill -0 "$cp" 2>/dev/null; then echo exited > "$d/v"
  elif [[ "${owner%% *}" != "$live" ]]; then echo stolen > "$d/v"
  else echo waiting > "$d/v"; fi
  kill "$cp" 2>/dev/null; wait "$cp" 2>/dev/null; kill "$live" 2>/dev/null; wait "$live" 2>/dev/null
  echo "$d"
}
d=$(stale_verdict "$subject")
check "live stale holder: warning printed" warned "$(cat "$d/w" 2>/dev/null || echo none)"
check "live stale holder: not stolen (lock names holder, waiter still waiting)" waiting "$(cat "$d/v")"

# mutations of a copy
mut 's/( set -C; echo/( echo/'
f0=$FAILED
check "MUTATION no noclobber: contenders overlap (RED)" overlap "$(overlap_of "$MUT")"
if (( FAILED == f0 )); then echo "MUTATION-RED: no noclobber: contenders overlap"; fi
# shellcheck disable=SC2016  # sed pattern, no expansion wanted
mut 's/\[\[ "\$pid" =~ \^\[0-9\]+\$ \]\] \&\& ! kill -0/false \&\& ! kill -0/'
f0=$FAILED
check "MUTATION no reclaim: waiter hangs (RED)" hung "$(dead_holder_of "$MUT")"
if (( FAILED == f0 )); then echo "MUTATION-RED: no reclaim: waiter hangs"; fi
# shellcheck disable=SC2016  # sed replacement, no expansion wanted
mut 's/warned=1/rm -f "$lock"; warned=1/'
d=$(stale_verdict "$MUT")
f0=$FAILED
check "MUTATION steal a live lock after the stale time (RED)" stolen "$(cat "$d/v")"
if (( FAILED == f0 )); then echo "MUTATION-RED: steal a live lock after the stale time"; fi
}

# ---- PREFLIGHT cases (10-15) ----------------------------------------------------------------------------------------------------
# Fixture: a bare origin, a worktree clone `wt` holding needs-<suite> files, a stub guard (--list-stale: every needs-X without a stamp
# $SUITE_STAMP_DIR/X; --red-only: red iff $FX_RED exists and PREPUSH_RED_MASTER is not fix) and a stub run-suite (stamps, and records
# whether the lock file existed at that moment: the "outside the lock" event).
mkdir -p "$T/stub"
cat > "$T/stub/guard.sh" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
  --list-stale) for f in needs-*; do [[ -e "$f" ]] || continue; n=${f#needs-}; [[ -e "$SUITE_STAMP_DIR/$n" ]] || printf 'stale\t%s\n' "$n"; done
                for f in defer-*; do [[ -e "$f" ]] || continue; printf 'deferred\t%s\n' "${f#defer-}"; done; exit 0 ;;   # a host-incapable suite: the real guard says deferred, CI runs it
  --red-only) if [[ -n "${FX_GUARD_PUSH:-}" && ! -e "$FX_GUARD_PUSH/pushed" ]]; then : > "$FX_GUARD_PUSH/pushed"   # the real guard fetches here (red-master check): master moves, nothing merges it
                ( cd "$FX_GUARD_PUSH/other" && git fetch -q origin && git checkout -q -B master origin/master && echo x > needs-b && git add needs-b && git commit -q -m moved && git push -q origin master ) >/dev/null 2>&1
                git fetch -q origin master >/dev/null 2>&1; fi
              [[ -e "${FX_RED:-/nonexistent}" && "${PREPUSH_RED_MASTER:-}" != fix ]] && exit 1; exit 0 ;;
esac
exit 2
STUB
cat > "$T/stub/run-suite.sh" <<'STUB'
#!/usr/bin/env bash
state=outside; grep -q " ${PWD##*/}\$" "$LAND_LOCK_DIR/land.lock" 2>/dev/null && state=INLOCK   # the lock names THIS worktree (a foreign holder is not us)
echo "$1 $state" >> "$FX_RUNS"; sleep "${FX_SLEEP:-0}"; touch "$SUITE_STAMP_DIR/$1"
STUB
fx() { # fx <needs...> : build fixture $T/fxN (origin, wt, other clone), print its dir
  local d needs=$*; d=$(mktemp -d "$T/fx.XXXXXX"); mkdir -p "$d/stamps"
  git init -q --bare "$d/origin.git" && git clone -q "$d/origin.git" "$d/wt" 2>/dev/null && git clone -q "$d/origin.git" "$d/other" 2>/dev/null
  ( cd "$d/wt" && git config user.email t@t && git config user.name t && git checkout -q -b master 2>/dev/null; echo base > base; git add base
    git commit -q -m base && git push -q origin master 2>/dev/null; git checkout -q -b feature
    for n in $needs; do echo x > "needs-$n"; git add "needs-$n"; done; git commit -q -m feature --allow-empty ) >/dev/null 2>&1
  ( cd "$d/other" && git config user.email t@t && git config user.name t && git checkout -q master 2>/dev/null ) >/dev/null 2>&1
  : > "$d/runs"; mkdir -p "$d/ll"; echo "$d"
}
fx_run() { # fx_run <fxdir> <lock-subject> [subject args...] : run in wt with the stubs; stderr -> <fxdir>/err ; rc printed
  local d=$1 s=$2; shift 2
  ( cd "$d/wt" && LAND_LOCK_PREFLIGHT=on LAND_LOCK_DIR="$d/ll" LAND_LOCK_POLL=1 LAND_LOCK_GUARD="$T/stub/guard.sh" LAND_LOCK_RUN_SUITE="$T/stub/run-suite.sh" \
      SUITE_STAMP_DIR="$d/stamps" FX_RUNS="$d/runs" FX_RED="$d/red" bash "$s" "$@" >/dev/null 2>"$d/err" ); echo $?
}
loglines() { [[ -f "$1/ll/land-lock.log" ]] && wc -l < "$1/ll/land-lock.log" | tr -d ' ' || echo 0; }
# stale_case SUBJECT : stale suite, no --refresh. prints refused (exit 3, no lock event, no log line, command not run) or acquired
stale_case() {
  local s=$1 d rc; d=$(fx a); rc=$(fx_run "$d" "$s" touch "$d/ran")
  if [[ "$rc" == 3 && ! -e "$d/ran" && "$(loglines "$d")" == 0 ]] && ! grep -q 'land-lock: acquired' "$d/err"; then echo refused; else echo acquired; fi
}

# 13: master moves between the preflight and the acquire. A live holder keeps the lock; once the subject printed "preflight ok" (the
# event) another clone pushes a commit that adds needs-b, and the holder lets go.
move_case() { # move_case <fixture dir> <subject> <args...> : prints the subject's rc
  local d=$1 s=$2 live n=0 sp; shift 2
  sleep 60 & live=$!; echo "$live $(date +%s) holder" > "$d/ll/land.lock"
  ( cd "$d/wt" && LAND_LOCK_PREFLIGHT=on LAND_LOCK_DIR="$d/ll" LAND_LOCK_POLL=1 LAND_LOCK_GUARD="$T/stub/guard.sh" LAND_LOCK_RUN_SUITE="$T/stub/run-suite.sh" \
      SUITE_STAMP_DIR="$d/stamps" FX_RUNS="$d/runs" bash "$s" "$@" touch "$d/ran" >/dev/null 2>"$d/err" ) & sp=$!
  while ! grep -q 'preflight ok' "$d/err" 2>/dev/null && kill -0 "$sp" 2>/dev/null && [[ $n -lt 600 ]]; do sleep 0.1; n=$((n + 1)); done
  ( cd "$d/other" && git fetch -q origin && git checkout -q -B master origin/master && echo x > needs-b && git add needs-b && git commit -q -m moved && git push -q origin master ) >/dev/null 2>&1
  kill "$live" 2>/dev/null; wait "$live" 2>/dev/null; rm -f "$d/ll/land.lock"
  wait "$sp"; echo $?
}

sec_B1() {
  MUT="$T/mut.B1.sh"
check "10 stale suite: refused before the lock (exit 3, never acquired, no log line)" refused "$(stale_case "$subject")"
d=$(fx a); fx_run "$d" "$subject" touch "$d/ran" >/dev/null
check "10 the refusal names the stale suite" yes "$(grep -q '^  a$' "$d/err" && echo yes || echo no)"

d=$(fx a b); rc=$(fx_run "$d" "$subject" --refresh touch "$d/ran")
check "11 --refresh: lands (exit 0, command ran)" "0 yes" "$rc $([[ -e "$d/ran" ]] && echo yes || echo no)"
check "11 --refresh: both suites ran OUTSIDE the lock (stub run-suite saw no lock file)" "a outside|b outside" "$(sort "$d/runs" | paste -sd'|' -)"

# 11b: a suite the guard DEFERS to CI (host needs unmet) is neither refused nor refreshed; a stale one beside it is refreshed as before
d=$(fx a); : > "$d/wt/defer-c"; rc=$(fx_run "$d" "$subject" --refresh touch "$d/ran")
check "11b deferred suite: not run by the preflight, the stale one is; lands (exit 0, command ran)" "0 yes a outside" "$rc $([[ -e "$d/ran" ]] && echo yes || echo no) $(paste -sd'|' "$d/runs")"
d=$(fx); : > "$d/wt/defer-c"; rc=$(fx_run "$d" "$subject" touch "$d/ran")
check "11b deferred suite alone, without --refresh: not refused (exit 0, command ran, nothing run)" "0 yes 0" "$rc $([[ -e "$d/ran" ]] && echo yes || echo no) $(wc -l < "$d/runs" | tr -d ' ')"
# shellcheck disable=SC2016  # sed pattern, no expansion wanted
mut 's/\$1=="stale" {print \$2}/$1=="stale" || $1=="deferred" {print $2}/'
d=$(fx); : > "$d/wt/defer-c"; rc=$(fx_run "$d" "$MUT" --refresh touch "$d/ran")
f0=$FAILED
check "11b MUTATION deferred listed as stale: the preflight runs it (RED)" "c outside" "$(paste -sd'|' "$d/runs")"
if (( FAILED == f0 )); then echo "MUTATION-RED: deferred listed as stale: the preflight runs it"; fi

d=$(fx); touch "$d/red"; rc=$(fx_run "$d" "$subject" touch "$d/ran")
check "12 red master: refused before the lock (exit 4, not acquired, no log line)" "4 no 0" "$rc $(grep -q 'land-lock: acquired' "$d/err" && echo yes || echo no) $(loglines "$d")"
d=$(fx); touch "$d/red"; rc=$( PREPUSH_RED_MASTER=fix fx_run "$d" "$subject" touch "$d/ran" )
check "12 red master + PREPUSH_RED_MASTER=fix: lands" "0 yes" "$rc $([[ -e "$d/ran" ]] && echo yes || echo no)"
d=$(fx a); fx_run "$d" "$subject" --refresh touch "$d/ran" >/dev/null
ln=$(tail -n1 "$d/ll/land-lock.log")
check "14 log line: start= wait= hold= outcome=" yes "$([[ "$ln" =~ ^start=[0-9T:Z-]+\ wait=[0-9]+s\ hold=[0-9]+s\ outcome=rc=0\ attempt=1\  ]] && echo yes || echo no)"
check "14 exactly one line per acquisition" 1 "$(loglines "$d")"
# mutation: no preflight -> the stale case takes the lock
# shellcheck disable=SC2016  # sed pattern, no expansion wanted
mut 's/preflight || exit \$?   # MUT:nopreflight/true/'
f0=$FAILED
check "MUTATION no preflight: the stale case acquires the lock (RED)" acquired "$(stale_case "$MUT")"
if (( FAILED == f0 )); then echo "MUTATION-RED: no preflight: the stale case acquires the lock"; fi
}

sec_B2() {
  MUT="$T/mut.B2.sh"
d=$(fx a); rc=$(move_case "$d" "$subject" --refresh)
check "13 master moved: released, refreshed outside, retried, landed (exit 0, command ran)" "0 yes" "$rc $([[ -e "$d/ran" ]] && echo yes || echo no)"
check "13 the log shows the retry then the landing (2 lines)" "retry-stale rc=0" "$(sed -n 's/.*outcome=\([^ ]*\) attempt.*/\1/p' "$d/ll/land-lock.log" | paste -sd' ' -)"
check "13 the new suite b ran OUTSIDE the lock" "a outside|b outside" "$(sort "$d/runs" | paste -sd'|' -)"
# 13c: the guard's own fetch moves master during the preflight (the real guard does, in its red-master check): the tip recorded for the
# in-lock comparison must be the one HEAD was merged with, so the lock still notices and re-merges.
guard_fetch_case() { # prints "<rc> <moved-notice yes|no> <has needs-b yes|no>"
  local d rc; d=$(fx a); touch "$d/stamps/a"
  rc=$( cd "$d/wt" && FX_GUARD_PUSH="$d" LAND_LOCK_PREFLIGHT=on LAND_LOCK_DIR="$d/ll" LAND_LOCK_POLL=1 LAND_LOCK_GUARD="$T/stub/guard.sh" LAND_LOCK_RUN_SUITE="$T/stub/run-suite.sh" \
      SUITE_STAMP_DIR="$d/stamps" FX_RUNS="$d/runs" FX_RED="$d/red" bash "$1" --refresh bash -c 'test -e needs-b' >/dev/null 2>"$d/err"; echo $? )
  echo "$rc $(grep -q 'master moved since the preflight' "$d/err" && echo yes || echo no)"
}
check "13c guard's own fetch moves master: the lock notices, re-merges, lands (rc 0, notice printed)" "0 yes" "$(guard_fetch_case "$subject")"
python3 -I -c 'import sys,re; t=open(sys.argv[1]).read(); r="  pre_tip=$(git rev-parse -q --verify \"$mref\" 2>/dev/null || echo none)\n"; assert t.count(r)==1; t=t.replace(r,"",1).replace("  echo \"land-lock: preflight ok", r+"  echo \"land-lock: preflight ok",1); open(sys.argv[2],"w").write(t)' "$subject" "$MUT"
cmp -s "$subject" "$MUT" && { echo "FAIL: pre_tip mutation did not change the subject" >&2; FAILED=$((FAILED + 1)); }
f0=$FAILED
check "MUTATION tip read after the guard calls: the guard-fetch move goes unnoticed (RED)" "1 no" "$(guard_fetch_case "$MUT")"
if (( FAILED == f0 )); then echo "MUTATION-RED: tip read after the guard calls: the guard-fetch move goes unnoticed"; fi
d=$(fx a); touch "$d/stamps/a"; rc=$(move_case "$d" "$subject")   # a is fresh, so only the moved master (needs-b) makes it stale
check "13 without --refresh: released and refused (exit 3, command not run, 1 log line)" "3 no 1" "$rc $([[ -e "$d/ran" ]] && echo yes || echo no) $(loglines "$d")"

}

sec_G() {
  MUT="$T/mut.G.sh"
# 15: the REAL guard's two new read-only modes (verdict code untouched; its own selftest is a separate suite)
realg="$root/scripts/prepush-guard.sh"
# a synthetic one-file diff (a few suites selected; the empty-tree base would select every suite, ~10 minutes of stamp checks under load)
sh_idx="$T/idx15"; sh_blob=$(git hash-object -w --stdin <<<'# x')
sh_head=$( export GIT_INDEX_FILE="$sh_idx" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t; git read-tree HEAD && git update-index --add --cacheinfo "100644,$sh_blob,scripts/tests/zz-new-selftest.sh" \
  && git commit-tree "$(git write-tree)" -p HEAD -m x 2>/dev/null )
if [[ -f "$realg" ]]; then
  # PERF (owner-authorized, speed only): the real guard's plan costs ~20 CPU-s per call and ~100 s under host load, so the independent calls run
  # CONCURRENTLY, each once: (1) the empty stamp dir, (2) a stamp dir holding ONE passing stamp for $X (written before the run, so no call waits on
  # another's output), (3) the mutated guard, (4) the three --red-only calls. $X is a suite the synthetic diff selects; (1) must list it, or the case is RED.
  gl() { ( cd "$root" && SUITE_STAMP_DIR="$1" bash "${2:-$realg}" --list-stale --base HEAD --head "$sh_head" 2>/dev/null ); }
  X=scripts/tests/suite-stamp-selftest.sh
  mkdir -p "$T/gst" "$T/gst2" "$T/gst3"; before=$(cd "$root" && git status --porcelain | shasum)
  sed 's/elif \[\[ "\$strc" != 0 \]\]; then/elif false; then/' "$realg" > "$T/pg-mut.sh"
  cmp -s "$realg" "$T/pg-mut.sh" && { echo "FAIL: guard mutation did not change the guard" >&2; FAILED=$((FAILED + 1)); }
  printf '#!/usr/bin/env bash\necho "${FX_CI:-success}"\n' > "$T/stub/ci.sh"
  d=$(fx)
  ro() { ( cd "$d/wt" && env -u CI -u GITHUB_ACTIONS PREPUSH_CI_STATUS="$T/stub/ci.sh" FX_CI="$1" ${2:+PREPUSH_RED_MASTER=$2} bash "$realg" --red-only 2>/dev/null ); echo "rc=$?"; }
  ( cd "$root" && SUITE_STAMP_DIR="$T/gst3" bash scripts/suite-stamp.sh write "$X" 0 ) >/dev/null 2>&1
  gl "$T/gst" > "$T/g.all" & p1=$!
  gl "$T/gst3" > "$T/g.stamped" & p2=$!
  gl "$T/gst2" "$T/pg-mut.sh" > "$T/g.mut" & p3=$!
  { ro failure | tail -n1; ro success | paste -sd'|' -; ro failure fix | tail -n1; } > "$T/g.ro" & p4=$!
  wait "$p1" "$p2" "$p3" "$p4"
  all=$(cat "$T/g.all")
  check "15 --list-stale: lists stale suites as 'stale<TAB>suite' (empty stamp dir)" yes "$([[ -n "$all" && "$(printf '%s\n' "$all" | grep -cv '^stale	')" == 0 && "$(printf '%s\n' "$all" | awk -F'\t' -v f="$X" '$2==f {n++} END {print n+0}')" == 1 ]] && echo yes || echo no)"
  check "15 --list-stale is read-only (no stamp written, tree unchanged)" "0 $before" "$(find "$T/gst" -type f | wc -l | tr -d ' ') $(cd "$root" && git status --porcelain | shasum)"
  check "15 --list-stale: a passing stamp removes the suite from the list" gone "$(awk -F'\t' -v f="$X" '$2==f {f="still"} END {print (f=="still") ? "still" : "gone"}' "$T/g.stamped")"
  f0=$FAILED
  check "15 MUTATION guard without its stamp test: nothing listed (RED)" empty "$([[ -z "$(cat "$T/g.mut")" ]] && echo empty || echo listed)"
  if (( FAILED == f0 )); then echo "MUTATION-RED: guard without its stamp test: nothing listed"; fi
  check "15 --red-only: red master refused (rc 1)" "rc=1" "$(sed -n 1p "$T/g.ro")"
  check "15 --red-only: green master passes silently (rc 0, nothing else run)" "rc=0" "$(sed -n 2p "$T/g.ro")"
  check "15 --red-only: fix declared passes (rc 0)" "rc=0" "$(sed -n 3p "$T/g.ro")"
fi
}

sec_C() {
  MUT="$T/mut.C.sh"
# 16: INSIDE REFRESH. The moved master makes suite b stale; its weight decides. Event-based: the stub run-suite records INLOCK/outside.
inside_case() { # inside_case <weight of b> [extra env assignments...] [-- subject args]: prints "<rc> <runs> <log outcomes> <fields of line 1>"
  local w=$1 d rc; shift; d=$(fx a); touch "$d/stamps/a"; printf 'a\t10\nb\t%s\n' "$w" > "$d/weights.tsv"
  # shellcheck disable=SC2163  # "$@" are NAME=value assignments: export handles them
  rc=$( export LAND_LOCK_WEIGHTS="$d/weights.tsv" "$@"; move_case "$d" "${INSIDE_SUBJECT:-$subject}" --refresh )
  # refresh_s is a difference of whole-second clock reads: assert only that it is present and a non-negative integer, never its value.
  local f4 n; f4=$(head -n1 "$d/ll/land-lock.log" | sed -n 's/.*attempt=\([0-9]*\) refresh=\([^ ]*\) refresh_s=\([0-9]*\)s.*/\1 \2 \3/p')
  n=${f4##* }; [[ -n "$f4" && "$n" =~ ^[0-9]+$ ]] && f4="${f4% *} num" || f4="${f4% *} bad"
  echo "$rc|$(sort "$d/runs" | paste -sd, -)|$(sed -n 's/.*outcome=\([^ ]*\) attempt.*/\1/p' "$d/ll/land-lock.log" | paste -sd' ' -)|$f4|$([[ -e "$d/ran" ]] && echo ran || echo noran)"
}
check "16 small stale set: refreshed INSIDE the lock, lands in ONE acquisition" "0|b INLOCK|rc=0|1 inside num|ran" "$(inside_case 10 LAND_LOCK_INSIDE_CAP_S=90)"
check "16 large stale set (200 s > cap): released, refreshed outside, retried" "0|b outside|retry-stale rc=0|1 over-cap num|ran" "$(inside_case 200 LAND_LOCK_INSIDE_CAP_S=90)"
check "16 unknown weight counts as over the cap: released and retried" "0|b outside|retry-stale rc=0|1 over-cap num|ran" "$(inside_case x LAND_LOCK_INSIDE_CAP_S=90)"
check "16 max hold exceeded during the inside refresh: released, logged (retry-maxhold, refresh=maxhold), then lands" "0|b INLOCK|retry-maxhold rc=0|1 maxhold num|ran" "$(inside_case 10 LAND_LOCK_MAX_HOLD_S=2 FX_SLEEP=3)"
d=$(fx a); touch "$d/stamps/a"; printf 'b\t10\n' > "$d/weights.tsv"; rc=$( export LAND_LOCK_WEIGHTS="$d/weights.tsv"; move_case "$d" "$subject" --refresh )
ln=$(head -n1 "$d/ll/land-lock.log")
check "16 log line fields: start wait hold outcome attempt refresh refresh_s who" yes "$([[ "$ln" =~ ^start=[0-9T:Z-]+\ wait=[0-9]+s\ hold=[0-9]+s\ outcome=rc=0\ attempt=1\ refresh=inside\ refresh_s=[0-9]+s\ who=wt$ ]] && echo yes || echo no)"
mut 's/^inside_cap=.*/inside_cap=0/'
f0=$FAILED
check "16 MUTATION cap zero: the small set is released (RED)" "retry-stale" "$(INSIDE_SUBJECT=$MUT inside_case 10 | cut -d'|' -f3 | cut -d' ' -f1)"
if (( FAILED == f0 )); then echo "MUTATION-RED: cap zero: the small set is released"; fi
mut 's/(( wsum <= inside_cap )); then   # MUT:insidecap/false; then/'
f0=$FAILED
check "16 MUTATION always release: the small set is released (RED)" "retry-stale" "$(INSIDE_SUBJECT=$MUT inside_case 10 | cut -d'|' -f3 | cut -d' ' -f1)"
if (( FAILED == f0 )); then echo "MUTATION-RED: always release: the small set is released"; fi
mut 's/(( wsum <= inside_cap )); then   # MUT:insidecap/true; then/'
f0=$FAILED
check "16 MUTATION cap ignored (never over): the large set is refreshed inside (RED)" "b INLOCK" "$(INSIDE_SUBJECT=$MUT inside_case 200 | cut -d'|' -f2)"
if (( FAILED == f0 )); then echo "MUTATION-RED: cap ignored (never over): the large set is refreshed inside"; fi
mut 's/^max_hold=.*/max_hold=999999999/'
f0=$FAILED
check "16 MUTATION hold never capped: the over-long refresh is not released (RED)" "rc=0" "$(INSIDE_SUBJECT=$MUT inside_case 10 LAND_LOCK_MAX_HOLD_S=2 FX_SLEEP=3 | cut -d'|' -f3)"
if (( FAILED == f0 )); then echo "MUTATION-RED: hold never capped: the over-long refresh is not released"; fi
}

sec_D() {
  MUT="$T/mut.D.sh"
# 17: REFUSALS LOG. A refusal BEFORE the lock writes one line to land-lock-refusals.log (cause + rc); land-lock.log stays untouched (10, 12).
rl() { sed -n "s/.*cause=\\([^ ]*\\) rc=\\([0-9]*\\) attempt=\\([0-9]*\\) who=wt\$/\\1 \\2 \\3/p" "$1/ll/land-lock-refusals.log" 2>/dev/null | paste -sd'|' -; }
refusal_stale() { local d; d=$(fx a); fx_run "$d" "${1:-$subject}" touch "$d/ran" >/dev/null; rl "$d"; }
refusal_red() { local d; d=$(fx); touch "$d/red"; fx_run "$d" "${1:-$subject}" touch "$d/ran" >/dev/null; rl "$d"; }
check "17 stale refusal: one refusals line (cause stale-after-1-rounds, rc 3)" "stale-after-1-rounds 3 1" "$(refusal_stale)"
check "17 red refusal: one refusals line (cause red, rc 4)" "red 4 1" "$(refusal_red)"
d=$(fx); ( cd "$d/wt" && echo c1 > base && git commit -qam c1 ) >/dev/null 2>&1
( cd "$d/other" && git fetch -q origin && git checkout -q -B master origin/master && echo c2 > base && git commit -qam c2 && git push -q origin master ) >/dev/null 2>&1
fx_run "$d" "$subject" touch "$d/ran" >/dev/null
check "17 merge-conflict refusal: other, rc 5" "other 5 1" "$(rl "$d")"
check "17 refusals do not touch land-lock.log" 0 "$(loglines "$d")"
d=$(fx); fx_run "$d" "$subject" bash -c 'exit 7' >/dev/null
check "17 non-zero in-lock exit: cause=command-failed on the acquisition line" yes "$(grep -q 'outcome=rc=7 .* who=wt cause=command-failed$' "$d/ll/land-lock.log" && echo yes || echo no)"
d=$(fx); fx_run "$d" "$subject" true >/dev/null
check "17 zero exit: no cause field on the acquisition line" no "$(grep -q 'cause=' "$d/ll/land-lock.log" && echo yes || echo no)"
mut 's/ >> "\$rlog" 2>\/dev\/null   # MUT:refusalline/ >\/dev\/null/'
f0=$FAILED
check "17 MUTATION no refusal line: the stale refusal leaves no line (RED)" "" "$(refusal_stale "$MUT")"
if (( FAILED == f0 )); then echo "MUTATION-RED: no refusal line: the stale refusal leaves no line"; fi
f0=$FAILED
check "17 MUTATION no refusal line: the red refusal leaves no line (RED)" "" "$(refusal_red "$MUT")"
if (( FAILED == f0 )); then echo "MUTATION-RED: no refusal line: the red refusal leaves no line"; fi
}

sec_E() {
  MUT="$T/mut.E.sh"
# 18: DETAIL LOG (land-lock-detail.log): one line per acquisition and per refusal, joined to the main logs by start= + who=; the main logs'
# shape is pinned by 10-17 and untouched. Event-based: shas are compared to the fixture origin's own tip, suites to the stub run-suite's record.
df() { sed -n "s/.*[ ]$2=\\([^ ]*\\).*/\\1/p" "$1" | head -n1; }   # df <file> <field> : value of the first line
otip() { git -C "$1/origin.git" rev-parse master | cut -c1-12; }
d=$(fx a b); fx_run "$d" "$subject" --refresh touch "$d/ran" >/dev/null; dl="$d/ll/land-lock-detail.log"; ml="$d/ll/land-lock.log"
check "18 acquisition: one detail line, same start= and who= as the land-lock.log line (join key)" "1 yes" "$(wc -l < "$dl" | tr -d ' ') $([[ "$(sed -n 's/^start=\([^ ]*\) .*/\1/p' "$dl")" == "$(sed -n 's/^start=\([^ ]*\) .*/\1/p' "$ml")" && "$(df "$dl" who)" == "$(df "$ml" who)" ]] && echo yes || echo no)"
check "18 acquisition: master sha at the preflight and at the acquire are the origin tip" "$(otip "$d") $(otip "$d")" "$(df "$dl" master_sha_preflight) $(df "$dl" master_sha_acquire)"
check "18 acquisition: preflight-refreshed suites listed, none stale inside, kind, no cause" "a,b none acquisition no" "$(df "$dl" refreshed) $(df "$dl" stale_inside) $(df "$dl" kind) $(grep -q 'cause=' "$dl" && echo yes || echo no)"
# inside refresh: master moves, b goes stale and is refreshed inside the lock; the acquire sha is the NEW tip, the preflight sha the old one
d=$(fx a); touch "$d/stamps/a"; printf 'b\t10\n' > "$d/weights.tsv"; old=$(otip "$d"); ( export LAND_LOCK_WEIGHTS="$d/weights.tsv"; move_case "$d" "$subject" --refresh ) >/dev/null; dl="$d/ll/land-lock-detail.log"
check "18 moved master, inside refresh: preflight sha = old tip, acquire sha = new tip, stale_inside=b, refreshed=b" "$old $(otip "$d") b b" "$(df "$dl" master_sha_preflight) $(df "$dl" master_sha_acquire) $(df "$dl" stale_inside) $(df "$dl" refreshed)"
# refusal: stale suite, joined to the refusals log
d=$(fx a b); fx_run "$d" "$subject" touch "$d/ran" >/dev/null; dl="$d/ll/land-lock-detail.log"; rlg="$d/ll/land-lock-refusals.log"
check "18 refusal: detail line kind=refusal, stale list a,b, cause as in the refusals log, same start= and who=" "refusal a,b stale-after-1-rounds yes" "$(df "$dl" kind) $(df "$dl" stale_inside) $(df "$dl" cause) $([[ "$(sed -n 's/^start=\([^ ]*\) .*/\1/p' "$dl")" == "$(sed -n 's/^start=\([^ ]*\) .*/\1/p' "$rlg")" && "$(df "$dl" who)" == "$(df "$rlg" who)" ]] && echo yes || echo no)"
d=$(fx a b c d e f g h i j); fx_run "$d" "$subject" touch "$d/ran" >/dev/null
check "18 a long list is capped at 8 names + a count" "a,b,c,d,e,f,g,h,+2" "$(df "$d/ll/land-lock-detail.log" stale_inside)"
# cause of an rc!=0: classified from the inner command's output; the exit code is untouched, the main line keeps cause=command-failed
cause_case() { local d rc; d=$(fx); rc=$(fx_run "$d" "${3:-$subject}" bash -c "$1; exit $2"); echo "$rc $(df "$d/ll/land-lock-detail.log" cause) $(grep -c 'cause=command-failed$' "$d/ll/land-lock.log")"; }
check "18 cause guard-refused (prepush-guard REFUSED in the output); exit code 1 kept; main line unchanged" "1 guard-refused 1" "$(cause_case 'echo "prepush-guard: REFUSED at the end check -- x" >&2' 1)"
check "18 cause push-failed (failed to push); exit code 1 kept" "1 push-failed 1" "$(cause_case 'echo "error: failed to push some refs to x" >&2' 1)"
check "18 cause merge-conflict (CONFLICT on stdout); exit code 1 kept" "1 merge-conflict 1" "$(cause_case 'echo "CONFLICT (content): Merge conflict in f"' 1)"
check "18 cause other (any other failure); exit code 7 kept" "7 other 1" "$(cause_case 'echo boom' 7)"
check "18 a guard refusal that also failed the push is guard-refused (the guard is the cause)" "1 guard-refused 1" "$(cause_case 'echo "prepush-guard: PUSH BLOCKED" >&2; echo "error: failed to push some refs" >&2' 1)"
d=$(fx); fx_run "$d" "$subject" true >/dev/null
check "18 success: no cause field on the detail line" no "$(grep -q 'cause=' "$d/ll/land-lock-detail.log" && echo yes || echo no)"
d=$(fx); ( export SECRET_TOKEN=hunter2zz; fx_run "$d" "$subject" bash -c 'echo hunter2zz; exit 3' >/dev/null )
check "18 neither env values nor command output reach the detail line" no "$(grep -q 'hunter2zz' "$d/ll/land-lock-detail.log" && echo yes || echo no)"
# 18 capture file (security finding): mktemp 0600, holds only derived cause words, gone after the run (also on INT), a planted symlink is not followed
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
cap_case() { # prints "<mode> <content> <left-after>" for an inner command that emits a secret-looking line and a push failure
  local s=$1 d=$T/cap.$RANDOM; mkdir -p "$d"
  LAND_LOCK_PREFLIGHT=off LAND_LOCK_DIR="$d" LAND_LOCK_POLL=1 bash "$s" bash -c 'echo "token=hunter2zz failed to push"; sleep 1; f=$(ls "$LAND_LOCK_DIR"/.land-lock-out.* | head -n1); (stat -c %a "$f" 2>/dev/null || stat -f %Lp "$f") > "$LAND_LOCK_DIR/m"; cat "$f" > "$LAND_LOCK_DIR/c"; exit 1' >/dev/null 2>&1
  echo "$(cat "$d/m" 2>/dev/null) $(paste -sd, "$d/c" 2>/dev/null) $(ls "$d"/.land-lock-out.* 2>/dev/null | wc -l | tr -d ' ')"
}
check "18 capture file: mode 600, only the derived cause word (no raw line), removed after the run" "600 push-failed 0" "$(cap_case "$subject")"
d=$T/capint; mkdir -p "$d"
LAND_LOCK_PREFLIGHT=off LAND_LOCK_DIR="$d" perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV' bash "$subject" sleep 30 >/dev/null 2> "$d/err" & pid=$!
n=0; while ! ls "$d"/.land-lock-out.* >/dev/null 2>&1 && [[ $n -lt 300 ]] && kill -0 "$pid" 2>/dev/null; do sleep 0.1; n=$((n + 1)); done
n=0; while ! grep -q 'land-lock: acquired' "$d/err" 2>/dev/null && [[ $n -lt 300 ]]; do sleep 0.1; n=$((n + 1)); done
had=$(ls "$d"/.land-lock-out.* 2>/dev/null | wc -l | tr -d ' '); kill -INT "$pid"; wait "$pid" 2>/dev/null
check "18 capture file exists while held and is gone after INT" "1 0" "$had $(ls "$d"/.land-lock-out.* 2>/dev/null | wc -l | tr -d ' ')"
d=$T/capsym; mkdir -p "$d"; echo keep > "$d/victim"
for g in 1 2 3; do ln -s "$d/victim" "$d/.land-lock-out.$g"; done; ln -s "$d/victim" "$d/.land-lock-out.XXXXXX"
LAND_LOCK_PREFLIGHT=off LAND_LOCK_DIR="$d" LAND_LOCK_POLL=1 bash "$subject" bash -c 'echo "failed to push"; sleep 1; exit 1' >/dev/null 2>&1
check "18 planted symlinks at guessable names are not followed (target untouched)" keep "$(cat "$d/victim")"
mut 's/mktemp "\${dir%\/}\/.land-lock-out.XXXXXX"/echo "${dir%\/}\/.land-lock-out.fixed"/'
f0=$FAILED
check "18 MUTATION predictable capture path: the planted symlink is followed (RED)" "keep,push-failed" "$( d=$T/capsym2; mkdir -p "$d"; echo keep > "$d/victim"; ln -s "$d/victim" "$d/.land-lock-out.fixed"; LAND_LOCK_PREFLIGHT=off LAND_LOCK_DIR="$d" LAND_LOCK_POLL=1 bash "$MUT" bash -c 'echo "failed to push"; sleep 1; exit 1' >/dev/null 2>&1; paste -sd, "$d/victim" )"
if (( FAILED == f0 )); then echo "MUTATION-RED: predictable capture path: the planted symlink is followed"; fi
# mutations: drop one field -> the line lacks it (RED)
mut 's/master_sha_acquire=/x_acquire=/'
d=$(fx a); fx_run "$d" "$MUT" --refresh touch "$d/ran" >/dev/null
f0=$FAILED
check "18 MUTATION master_sha_acquire dropped: the field is gone (RED)" "" "$(df "$d/ll/land-lock-detail.log" master_sha_acquire)"
if (( FAILED == f0 )); then echo "MUTATION-RED: master_sha_acquire dropped: the field is gone"; fi
mut 's/stale_inside=/x_stale=/'
d=$(fx a); fx_run "$d" "$MUT" touch "$d/ran" >/dev/null
f0=$FAILED
check "18 MUTATION stale_inside dropped: the refusal line lacks it (RED)" "" "$(df "$d/ll/land-lock-detail.log" stale_inside)"
if (( FAILED == f0 )); then echo "MUTATION-RED: stale_inside dropped: the refusal line lacks it"; fi
mut 's/prepush-guard: \.\*(REFUSED|BLOCKED)|PUSH BLOCKED/NOMATCH/'
f0=$FAILED
check "18 MUTATION guard classification removed: guard refusal reads other (RED)" "1 other 1" "$(cause_case 'echo "prepush-guard: REFUSED at the end check -- x" >&2' 1 "$MUT")"
if (( FAILED == f0 )); then echo "MUTATION-RED: guard classification removed: guard refusal reads other"; fi
}

sec_F() {
  MUT="$T/mut.F.sh"
# 19: a MALFORMED weights table, end to end through the real flow (new section; p380). Suite b has a VALID row (10 s, inside the cap) but another row
# is malformed: the table is refused as a whole, the stale weight is `unknown`, and the landing must NOT refresh inside the lock (released, refreshed outside).
bad_case() { # bad_case <table text, printf format> [extra env...]: prints "<rc>|<runs>|<log outcomes>"
  local tbl=$1 d rc; shift; d=$(fx a); touch "$d/stamps/a"; printf "$tbl" > "$d/weights.tsv"
  # shellcheck disable=SC2163
  rc=$( export LAND_LOCK_WEIGHTS="$d/weights.tsv" LAND_LOCK_INSIDE_CAP_S=90 "$@"; move_case "$d" "${INSIDE_SUBJECT:-$subject}" --refresh )
  echo "$rc|$(sort "$d/runs" | paste -sd, -)|$(sed -n 's/.*outcome=\([^ ]*\) attempt.*/\1/p' "$d/ll/land-lock.log" | paste -sd' ' -)"
}
check "19 good table (control): b's 10 s row refreshes INSIDE the lock" "0|b INLOCK|rc=0" "$(bad_case 'a\t10\nb\t10\n')"
check "19 malformed row elsewhere (c<TAB>abc): refused as a whole, refreshed OUTSIDE, retried" "0|b outside|retry-stale rc=0" "$(bad_case 'a\t10\nb\t10\nc\tabc\n')"
check "19 CR in a row: refused as a whole, refreshed OUTSIDE, retried" "0|b outside|retry-stale rc=0" "$(bad_case 'a\t10\nb\t10\r\n')"
check "19 comment-only table: refused, refreshed OUTSIDE, retried" "0|b outside|retry-stale rc=0" "$(bad_case '# nothing\n')"
mut 's/if weights_invalid; then echo unknown; return; fi/if false; then :; fi/'
check "19 MUTATION table validation dropped: the bad table's b row refreshes inside (RED)" "0|b INLOCK|rc=0" "$(INSIDE_SUBJECT=$MUT bad_case 'a\t10\nb\t10\nc\tabc\n')"
mut 's|\[\[ "\$wsum" =~ \^\[0-9\]+\$ \]\] && (( wsum <= inside_cap ))|[[ "$wsum" =~ ^[0-9]+$ \|\| "$wsum" == unknown ]] \&\& (( ${wsum//unknown/0} <= inside_cap ))|'
check "19 MUTATION unknown acts as fresh: the bad table refreshes inside (RED)" "0|b INLOCK|rc=0" "$(INSIDE_SUBJECT=$MUT bad_case 'a\t10\nb\t10\nc\tabc\n')"
# 19 raw-output scratch (security finding): the FIFOs live in ONE private mktemp -d (0700, FIFOs 0600), never beside a visible name; the dir is gone after the run
od_case() { # prints "<dir mode> <log mode> <dirs left after>"
  local s=$1 d=$T/od.$RANDOM; mkdir -p "$d/tmp"
  TMPDIR="$d/tmp" LAND_LOCK_PREFLIGHT=off LAND_LOCK_DIR="$d" bash "$s" bash -c 'echo hi; sleep 1; x=$(ls -d "$TMPDIR"/land-lock.* | head -n1); (stat -c %a "$x" 2>/dev/null || stat -f %Lp "$x") > "$LAND_LOCK_DIR/m"; (stat -c %a "$x/so" 2>/dev/null || stat -f %Lp "$x/so") >> "$LAND_LOCK_DIR/m"' >/dev/null 2>&1
  echo "$(paste -sd' ' "$d/m" 2>/dev/null) $(ls -d "$d"/tmp/land-lock.* 2>/dev/null | wc -l | tr -d ' ')"
}
check "19 scratch dir: mode 700, scan FIFO mode 600, directory removed after the run" "700 600 0" "$(od_case "$subject")"
mut 's/(umask 077; mkfifo/(umask 022; mkfifo/'
check "19 MUTATION FIFOs created under a lax umask: world-readable (RED)" "700 644 0" "$(od_case "$MUT")"
}

sec_H() {
  MUT="$T/mut.H.sh"
# 20 NETWORK RETRY (2026-12-24): the in-lock command is re-run, inside the lock, on a network-class failure only (rc 128 + connect words, or rc 141);
# fake "git push" = a script that fails the first $2 runs with rc $1 and message $3, then succeeds. prints "rc|runs|gave-up"
net_case() { # <subject> <rc> <failing runs> <message>
  local s=$1 d; d=$(mktemp -d "$T/net.XXXXXX"); : > "$d/runs"
  printf '%s\n' '#!/usr/bin/env bash' 'echo x >> "$1/runs"; n=$(wc -l < "$1/runs")' 'if (( n <= $3 )); then echo "$4" >&2; exit "$2"; fi; exit 0' > "$d/push.sh"
  LAND_LOCK_NET_BACKOFF="0 0 0" LAND_LOCK_DIR="$d/ll" LAND_LOCK_POLL=1 bash "$s" bash "$d/push.sh" "$d" "$2" "$3" "$4" > "$d/out" 2> "$d/err"; local rc=$?
  echo "$rc|$(wc -l < "$d/runs" | tr -d ' ')|$(grep -c 'GIVING UP' "$d/err")"
}
SSHM="ssh: connect to host github.com port 22: Operation timed out
fatal: Could not read from remote repository."
check "20 transient network failure (rc 128, 2 failures) is retried and lands" "0|3|0" "$(net_case "$subject" 128 2 "$SSHM")"
check "20 SIGPIPE (rc 141) from the push is retried and lands" "0|2|0" "$(net_case "$subject" 141 1 "broken pipe")"
check "20 three failures + the 4th also failing: gives up with a clear message (rc 128, 4 runs)" "128|4|1" "$(net_case "$subject" 128 9 "$SSHM")"
check "20 guard refusal (rc 1, PUSH BLOCKED) is NOT retried" "1|1|0" "$(net_case "$subject" 1 1 "prepush-guard: PUSH BLOCKED")"
check "20 timed-out words with rc 1 are NOT retried (strict rc)" "1|1|0" "$(net_case "$subject" 1 1 "$SSHM")"
check "20 non-fast-forward rejection is NOT retried" "1|1|0" "$(net_case "$subject" 1 1 " ! [rejected]        HEAD -> master (non-fast-forward)
error: failed to push some refs")"
check "20 a rejection that ends rc 141 is vetoed, NOT retried" "141|1|0" "$(net_case "$subject" 141 1 " ! [rejected] HEAD -> master (non-fast-forward)")"
check "20 rc 128 without a network phrase (fatal: not a repo) is NOT retried" "128|1|0" "$(net_case "$subject" 128 1 "fatal: not a git repository")"
mut 's/(( is_net \&\& net_try < net_max ))/(( 0 ))/'
f0=$FAILED; check "20 MUTATION no retry: the transient failure dies (RED)" "128|1|1" "$(net_case "$MUT" 128 2 "$SSHM")"; if (( FAILED == f0 )); then echo "MUTATION-RED: 20 no retry: the transient failure dies"; fi
mut 's/net_try < net_max/1/'
f0=$FAILED; check "20 MUTATION unbounded retry: never gives up (RED)" "0|6|0" "$(net_case "$MUT" 128 5 "$SSHM")"; if (( FAILED == f0 )); then echo "MUTATION-RED: 20 unbounded retry: never gives up"; fi
mut 's/(( is_net )) \&\& tail [^;]*; then is_net=0; fi   # MUT:netveto/false; then :; fi/'
f0=$FAILED; check "20 MUTATION no veto: a rejected push that ended 141 is retried (RED)" "0|2|0" "$(net_case "$MUT" 141 1 " ! [rejected] HEAD -> master (non-fast-forward)")"; if (( FAILED == f0 )); then echo "MUTATION-RED: 20 no veto: a rejected push that ended 141 is retried"; fi
mut 's/(( rc == 128 )) \&\& tail/(( rc != 0 )) \&\& tail/'
f0=$FAILED; check "20 MUTATION rc not strict: a rc 1 with timeout words is retried (RED)" "0|2|0" "$(net_case "$MUT" 1 1 "$SSHM")"; if (( FAILED == f0 )); then echo "MUTATION-RED: 20 rc not strict: a rc 1 with timeout words is retried"; fi
}

# ---- driver: the sections are independent (own fixtures under $T, own mutant file $MUT, own counters), so they run as concurrent background
# jobs, each streaming to its own file. Every section's counters are read back; a section that died without reporting is a FAIL.
# No wait, poll or timeout bound of any case was changed. Output is replayed in section order.
SECS="A B1 B2 C D E F G H"
for s in $SECS; do
  ( CASES=0; FAILED=0; "sec_$s"; echo "$CASES $FAILED" > "$T/count.$s" ) > "$T/out.$s" 2> "$T/err.$s" &
  eval "pid_$s=$!"
done
for s in $SECS; do
  eval "wait \$pid_$s" 2>/dev/null
  echo "land-lock-selftest: section $s done" >&2
done
for s in $SECS; do
  cat "$T/out.$s"; cat "$T/err.$s" >&2
  if read -r c f < "$T/count.$s" 2>/dev/null; then CASES=$((CASES + c)); FAILED=$((FAILED + f))
  else echo "  FAIL section $s did not report (died before its end)" >&2; FAILED=$((FAILED + 1)); fi
done
if [[ $FAILED -eq 0 ]]; then echo "land-lock-selftest: ok, $CASES cases, 0 failed"; exit 0; fi
echo "land-lock-selftest: $CASES cases, $FAILED failed"; exit 1
