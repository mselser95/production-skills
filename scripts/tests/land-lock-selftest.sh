#!/usr/bin/env bash
# land-lock-selftest.sh -- scripts/land-lock.sh admits ONE landing at a time per host. Cases: (1) two contenders serialize (their
# critical sections never overlap); (2) a dead holder's lock is reclaimed; (3) the command's exit status passes through; (4) the lock
# is released on INT and on TERM; (5) the held time is reported; (6) a live holder past LAND_LOCK_STALE_MIN is warned about and NOT
# stolen. Mutations of a copy must go RED: (7) no noclobber -> the two contenders overlap; (8) no dead-holder reclaim -> the waiter
# hangs (bounded by a test timeout); (9) a contender that steals a live lock after the stale time. LAND_LOCK=<file> swaps the subject. Needs bash 3.2+, no GNU timeout.
# Why: the 2026-12-14 livelock of ~10 agents pushing from one host (notes/cycles/2026-12-14-landing-throughput.md).
# provenance: candidate; ttl: 2027-03-14; pinning: true
# Exit: 0 all cases ok - 1 a case failed - 2 cannot run.
set -uo pipefail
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
mut() { sed "$1" "$subject" > "$T/mut.sh"; cmp -s "$subject" "$T/mut.sh" && echo "FAIL: mutation '$1' did not change the subject" >&2 && FAILED=$((FAILED + 1)); }
mut 's/( set -C; echo/( echo/'
check "MUTATION no noclobber: contenders overlap (RED)" overlap "$(overlap_of "$T/mut.sh")"
# shellcheck disable=SC2016  # sed pattern, no expansion wanted
mut 's/\[\[ "\$pid" =~ \^\[0-9\]+\$ \]\] \&\& ! kill -0/false \&\& ! kill -0/'
check "MUTATION no reclaim: waiter hangs (RED)" hung "$(dead_holder_of "$T/mut.sh")"
# shellcheck disable=SC2016  # sed replacement, no expansion wanted
mut 's/warned=1/rm -f "$lock"; warned=1/'
d=$(stale_verdict "$T/mut.sh")
check "MUTATION steal a live lock after the stale time (RED)" stolen "$(cat "$d/v")"

if [[ $FAILED -eq 0 ]]; then echo "land-lock-selftest: ok, $CASES cases, 0 failed"; exit 0; fi
echo "land-lock-selftest: $CASES cases, $FAILED failed"; exit 1
