#!/usr/bin/env bash
# land-lock.sh -- ONE landing at a time per host. Usage: land-lock.sh <cmd> [args...]
# Hold it across the WHOLE landing (fetch + merge origin/master + stale suites + git push) so master does not move under
# you and your fresh suite stamps stay fresh. Do ALL slow work BEFORE taking it. Never hold it while waiting on CI.
# Mechanism: a lock file created with noclobber (atomic create) holding "<pid> <time> <dir>". A holder whose pid is dead is
# reclaimed. A LIVE holder is never stolen: after LAND_LOCK_STALE_MIN minutes held, the waiter only prints a warning.
# On exit (also INT/TERM) the lock is released if still ours, and the held time is printed. Exit status is the command's.
# Env: LAND_LOCK_DIR   directory of the lock file (default ${TMPDIR:-/tmp}; use a path shared by every pusher of the host)
#      LAND_LOCK_NAME  lock file name (default land.lock)
#      LAND_LOCK_STALE_MIN  warn when the holder has held longer than this many minutes (default 15)
#      LAND_LOCK_POLL  seconds between attempts (default 5)
# Exit: command's status - 2 usage - 130/143 interrupted while waiting or holding.
set -u
[[ $# -ge 1 ]] || { echo "usage: land-lock.sh <cmd> [args...]" >&2; exit 2; }
dir="${LAND_LOCK_DIR:-${TMPDIR:-/tmp}}"
lock="${dir%/}/${LAND_LOCK_NAME:-land.lock}"
stale_s=$(( ${LAND_LOCK_STALE_MIN:-15} * 60 ))
poll="${LAND_LOCK_POLL:-5}"
mkdir -p "$dir" || exit 2
now() { date +%s; }
me="$$ $(now) ${PWD##*/}"
waited=0; warned=0

create() { ( set -C; echo "$me" > "$lock" ) 2>/dev/null; }
while ! create; do
  owner=$(cat "$lock" 2>/dev/null || true)
  pid=${owner%% *}
  if [[ "$pid" =~ ^[0-9]+$ ]] && ! kill -0 "$pid" 2>/dev/null; then
    echo "land-lock: reclaiming lock of dead holder: $owner" >&2
    rm -f "$lock"; continue
  fi
  if (( waited % 60 == 0 )); then echo "land-lock: waiting; held by: $owner" >&2; fi
  since=$(echo "$owner" | cut -d" " -f2)
  if [[ "$since" =~ ^[0-9]+$ ]] && (( $(now) - since > stale_s )) && (( warned == 0 )); then
    echo "land-lock: WARNING holder ($owner) has held the lock over $((stale_s / 60)) min; NOT stealing a live pid" >&2
    warned=1
  fi
  sleep "$poll"; waited=$((waited + poll))
done
t0=$(now)
release() {
  local rc=$?
  trap - EXIT
  if [[ "$(cat "$lock" 2>/dev/null)" == "$me" ]]; then rm -f "$lock"; fi
  echo "land-lock: released; held $(( $(now) - t0 ))s" >&2
  exit "$rc"
}
trap release EXIT
child=
stop() { [[ -n "$child" ]] && kill "$child" 2>/dev/null; exit "$1"; }
trap 'stop 130' INT
trap 'stop 143' TERM
echo "land-lock: acquired after ${waited}s ($me)" >&2
# The command runs in the background + wait so a signal reaches our trap at once (bash defers traps until a foreground child ends).
"$@" <&0 &
child=$!
wait "$child"
