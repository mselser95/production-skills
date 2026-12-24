#!/usr/bin/env bash
# land-lock.sh -- ONE landing at a time per host. Usage: land-lock.sh [--refresh] <cmd> [args...]   |   land-lock.sh --refresh-only
# --refresh-only (the landing train's last step): run the preflight's stale-list + refresh on the CURRENT tip, exactly the code
# --refresh runs, but no fetch/merge, no red-master check, no lock, no command, never a push. Exit 0 all fresh, 8 a suite failed
# (named on stderr, its output above), 3/2 as the preflight.
# Hold it across the WHOLE landing (fetch + merge origin/master + stale suites + git push) so master does not move under
# you and your fresh suite stamps stay fresh. Do ALL slow work first. Never hold it while waiting on CI.
# PREFLIGHT (before the lock is ever taken; measured 2026-12-15: 14 of 17 in-lock guard runs were blocked, 91 % of the lock
# time went to attempts that did not land): in the current worktree (1) merge origin/master, (2) refuse while master is red
# unless PREPUSH_RED_MASTER=fix (the guard's own check: prepush-guard.sh --red-only), (3) ask the guard which suites have no
# fresh passing stamp (prepush-guard.sh --list-stale, read-only) and, if any, REFUSE with the list (exit 3), or with --refresh run
# them through run-suite.sh with the caller's SUITE_STAMP_DIR, still OUTSIDE the lock, and re-list. Only then wait for the lock.
# Inside the lock: if master moved since the preflight, re-merge and re-list; anything stale -> release, go back to the preflight
# (so --refresh re-stamps outside, the default refuses), at most LAND_LOCK_RETRIES (default 3) times.
# INSIDE REFRESH: when that re-merge leaves a SMALL stale set (sum of its weights in LAND_LOCK_WEIGHTS <= LAND_LOCK_INSIDE_CAP_S, default
# 90; a suite with no weight row counts as over the cap), the suites run INSIDE the lock (the lock is already ours, so master cannot
# move again), the set is re-listed and the command runs: one acquisition lands. A larger set keeps the release-and-retry above.
# LAND_LOCK_MAX_HOLD_S (default 300) bounds the hold: past it the lock is released (outcome retry-maxhold) and the round retried.
# Log: ONE line per acquisition, appended when the lock is released:
#   start=<utc> wait=<s> hold=<s> outcome=<..> attempt=<n> refresh=<none|inside|over-cap|maxhold|failed> refresh_s=<s> who=<dir>
# DETAIL log (land-lock-detail.log, LAND_LOCK_DETAIL_LOG): ONE line per acquisition AND per pre-lock refusal, joined to the two logs above by
#   the same start= and who= values; the two logs keep their shape byte for byte. Fields (never env values or command output, only sha/suite names):
#   start=<utc> who=<dir> kind=<acquisition|refusal> master_sha_preflight=<12 hex|none> master_sha_acquire=<12 hex|none|-> refreshed=<suites|none>
#   stale_inside=<suites|none> [cause=<guard-refused|push-failed|merge-conflict|other|guard-unreadable|refresh-failed|<refusal cause>>]
#   refreshed = suites run by the preflight (outside the lock) and by the inside refresh, stale_inside = suites found stale in the lock after the
#   re-merge (a refusal: the suites it listed). Lists are comma-joined, capped at 8 names (+N more). cause on an rc!=0 acquisition is classified
#   from the inner command's output (merge CONFLICT > prepush-guard REFUSED/BLOCKED > failed to push / rejected > other); the output is
#   teed through and scanned line by line, only the derived cause WORDS are kept (a 0600 mktemp file, removed on EXIT/INT/TERM), never a line
#   of it; the exit code is the command's.
# Mechanism: a lock file created with noclobber (atomic create) holding "<pid> <time> <dir>". A holder whose pid is dead is
# reclaimed. A LIVE holder is never stolen: after LAND_LOCK_STALE_MIN minutes held, the waiter only prints a warning.
# On exit (also INT/TERM) the lock is released if still ours, and the held time is printed. Exit status is the command's.
# Env: LAND_LOCK_DIR   directory of the lock file + log (default: the directory of this script when it is NOT a repo `scripts/`
#                      dir, else ${TMPDIR:-/tmp}; use a path shared by every pusher of the host)
#      LAND_LOCK_NAME  lock file name (default land.lock)      LAND_LOCK_LOG  log file (default $LAND_LOCK_DIR/land-lock.log)
#      LAND_LOCK_STALE_MIN  warn when the holder has held longer than this many minutes (default 15)
#      LAND_LOCK_POLL  seconds between attempts (default 5)    LAND_LOCK_RETRIES  preflight/lock rounds (default 3)
#      LAND_LOCK_PREFLIGHT=off  skip the preflight and the in-lock re-check (not a landing: plain mutual exclusion)
#      LAND_LOCK_GUARD / LAND_LOCK_RUN_SUITE  guard and suite runner (default scripts/prepush-guard.sh, scripts/run-suite.sh)
#      LAND_LOCK_INSIDE_CAP_S  weight sum (s) up to which stale suites are refreshed inside the lock (default 90)
#      LAND_LOCK_MAX_HOLD_S    hard cap on the hold (s, default 300)    LAND_LOCK_WEIGHTS  weights tsv (default benchmarks/selftest-weights.tsv)
#      LAND_LOCK_NET_RETRIES  retries of the command on a network-class failure (rc 128 + connect words, or rc 141; default 3), LAND_LOCK_NET_BACKOFF sleeps (default "5 15 45")
#      LAND_LOCK_REMOTE  remote and branch to merge (default "origin master")
# REFUSALS (before the lock, no acquisition, so no land-lock.log line): one line in land-lock-refusals.log (LAND_LOCK_REFUSALS_LOG):
#   start=<utc> cause=<red|stale-after-N-rounds|other> rc=<3|4|5|6|8|2> attempt=<n> who=<dir>
# A non-zero in-lock exit adds ` cause=<command-failed|merge-conflict|guard-unreadable|refresh-failed>` to its land-lock.log line.
# Exit: command's status - 2 usage/guard unreadable - 3 stale suites (refused) - 4 master red (refused) - 5 merge conflict
#       - 6 retries exhausted - 8 a refresh suite failed - 130/143 interrupted while waiting or holding.
set -u
refresh=0; refresh_only=0
while [[ "${1:-}" == --* ]]; do
  case "$1" in
    --refresh) refresh=1; shift ;;
    --refresh-only) refresh=1; refresh_only=1; shift ;;
    --) shift; break ;;
    *) echo "land-lock: unknown option $1" >&2; exit 2 ;;
  esac
done
(( refresh_only )) || [[ $# -ge 1 ]] || { echo "usage: land-lock.sh [--refresh] <cmd> [args...] | land-lock.sh --refresh-only" >&2; exit 2; }
sd=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
if [[ "${sd##*/}" == scripts ]]; then defdir="${TMPDIR:-/tmp}"; else defdir="$sd"; fi
dir="${LAND_LOCK_DIR:-$defdir}"
lock="${dir%/}/${LAND_LOCK_NAME:-land.lock}"
log="${LAND_LOCK_LOG:-${dir%/}/land-lock.log}"
rlog="${LAND_LOCK_REFUSALS_LOG:-${dir%/}/land-lock-refusals.log}"
stale_s=$(( ${LAND_LOCK_STALE_MIN:-15} * 60 ))
poll="${LAND_LOCK_POLL:-5}"
max_rounds="${LAND_LOCK_RETRIES:-3}"
guard="${LAND_LOCK_GUARD:-scripts/prepush-guard.sh}"
runsuite="${LAND_LOCK_RUN_SUITE:-scripts/run-suite.sh}"
inside_cap="${LAND_LOCK_INSIDE_CAP_S:-90}"
max_hold="${LAND_LOCK_MAX_HOLD_S:-300}"   # MUT:maxhold
weights="${LAND_LOCK_WEIGHTS:-benchmarks/selftest-weights.tsv}"
remote="${LAND_LOCK_REMOTE:-origin master}"
net_max="${LAND_LOCK_NET_RETRIES:-3}"; net_backoff="${LAND_LOCK_NET_BACKOFF:-5 15 45}"   # network-class retries of the in-lock command, and their sleeps (s)
mkdir -p "$dir" || exit 2
dlog="${LAND_LOCK_DETAIL_LOG:-${dir%/}/land-lock-detail.log}"
od=""; outf=""   # od: private mktemp -d (0700) holding the FIFOs and the raw tee logs; outf: private mktemp (0600) holding ONLY derived cause words, made at the acquisition, removed on every exit
now() { date +%s; }
cap_list() { # comma-join its words, at most 8 names, "+N" for the rest; "none" when empty
  local n=0 out="" w; for w in "$@"; do n=$((n + 1)); (( n <= 8 )) && out="${out:+$out,}$w"; done
  (( n > 8 )) && out="$out,+$((n - 8))"; echo "${out:-none}"
}
scan_cause() { # stdin: the inner command's output, line by line; appends ONLY derived cause words to $outf (never a line of the output)
  awk '/CONFLICT \(|Automatic merge failed/ {print "merge-conflict"; fflush()} /prepush-guard: .*(REFUSED|BLOCKED)|PUSH BLOCKED/ {print "guard-refused"; fflush()} /failed to push|\[(remote )?rejected\]|remote rejected/ {print "push-failed"; fflush()} /Could not read from remote repository|Connection timed out|Operation timed out/ {print "net-failure"; fflush()}' >> "$outf"
}
classify_cmd_failure() { # the cause words -> one cause (merge-conflict > guard-refused > push-failed > other)
  local w; for w in merge-conflict guard-refused push-failed; do grep -qx "$w" "$outf" 2>/dev/null && { echo "$w"; return; }; done; echo other
}
detail_line() { # <kind> <start> <acquire sha> <cause>
  printf 'start=%s who=%s kind=%s master_sha_preflight=%s master_sha_acquire=%s refreshed=%s stale_inside=%s%s\n' "$2" "${PWD##*/}" "$1" \
    "${pre_tip:0:12}" "$3" "$(cap_list $pf_refreshed $in_refreshed)" "$(cap_list $pf_stale $in_stale)" "${4:+ cause=$4}" >> "$dlog" 2>/dev/null   # MUT:detailfield
}
me="$$ $(now) ${PWD##*/}"
pf_refreshed=""; in_refreshed=""; pf_stale=""; in_stale=""; acq_sha=-; dcause=""
held=0; outcome=""; cause=""; rf_out=none; rf_s=0; child=; t_req=$(now); t0=0; waited=0; round=0
mref="${remote%% *}/${remote##* }"

do_release() { # <outcome>: append the log line, drop the lock if still ours
  local oc="$1" hold=$(( $(now) - t0 ))
  detail_line acquisition "$(date -u -r "$t_req" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo "$t_req")" "${acq_sha:0:12}" "${dcause:-$cause}"
  if [[ "$(cat "$lock" 2>/dev/null)" == "$me" ]]; then rm -f "$lock"; fi
  printf 'start=%s wait=%ss hold=%ss outcome=%s attempt=%s refresh=%s refresh_s=%ss who=%s%s\n' "$(date -u -r "$t_req" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo "$t_req")" \
    "$waited" "$hold" "$oc" "$round" "$rf_out" "$rf_s" "${PWD##*/}" "${cause:+ cause=$cause}" >> "$log" 2>/dev/null
  echo "land-lock: released; held ${hold}s" >&2
  held=0
}
refuse_line() { # <rc> <cause>: one line in the REFUSALS log for a refusal BEFORE the lock (no acquisition, so land-lock.log has none)
  local ts; ts=$(date -u +%Y-%m-%dT%H:%M:%SZ); detail_line refusal "$ts" - "$2"
  printf 'start=%s cause=%s rc=%s attempt=%s who=%s\n' "$ts" "$2" "$1" "$round" "${PWD##*/}" >> "$rlog" 2>/dev/null   # MUT:refusalline
}
refuse() { refuse_line "$1" "$2"; exit "$1"; }
on_exit() {
  local rc=$?
  trap - EXIT
  if [[ -n "$outf" && -f "$outf" ]]; then (( held && rc != 0 )) && [[ "$outcome" == rc=* ]] && dcause=$(classify_cmd_failure); fi
  [[ -n "$outf" ]] && rm -f "$outf"
  [[ -n "$od" ]] && rm -rf "$od"
  if (( held && rc != 0 )) && [[ -z "$cause" && "$outcome" == rc=* ]]; then cause=command-failed; fi
  if (( held )); then do_release "${outcome:-interrupted rc=$rc}"; fi
  exit "$rc"
}
trap on_exit EXIT
stop() { [[ -n "$child" ]] && kill "$child" 2>/dev/null; exit "$1"; }
trap 'stop 130' INT
trap 'stop 143' TERM

# ---- preflight (outside the lock) -------------------------------------------------------------------------------------------------
merge_master() { # fetch + merge; a conflict is aborted so the worktree is left clean
  # shellcheck disable=SC2086  # $remote is "<remote> <branch>"
  git fetch -q $remote >/dev/null 2>&1 || { echo "land-lock: cannot fetch $remote" >&2; return 1; }
  git merge --no-edit "$mref" >/dev/null 2>&1 || { git merge --abort >/dev/null 2>&1; return 1; }
}
list_stale() { # prints the stale suites, one per line; rc 2 when the guard cannot answer
  local out rc
  out=$(bash "$guard" --list-stale 2>/dev/null); rc=$?
  (( rc == 0 )) || return 2
  printf '%s\n' "$out" | awk -F'\t' '$1=="stale" {print $2}'
}
preflight() { # logs every refusal (refusals log), then returns its code
  local rc; preflight_checks; rc=$?
  case "$rc" in 0) ;; 4) refuse_line 4 red ;; 3) refuse_line 3 "stale-after-${round}-rounds" ;; *) refuse_line "$rc" other ;; esac
  return "$rc"
}
preflight_checks() { # sets pre_tip; returns the exit code to refuse with, 0 to go on
  local stale s rc
  pre_tip=none; pf_stale=""
  if (( refresh_only )); then pre_tip=$(git rev-parse -q --verify HEAD 2>/dev/null || echo none); else
  merge_master || { echo "land-lock: REFUSED before the lock: merging $mref conflicts or fails; resolve outside, retry" >&2; return 5; }
  # The tip HEAD now contains, read BEFORE any guard call: the guard fetches too (its red-master check), which moves $mref without
  # a merge; reading the tip after that would call an unmerged master "the preflight's" and the in-lock check would not see it move.
  pre_tip=$(git rev-parse -q --verify "$mref" 2>/dev/null || echo none)
  bash "$guard" --red-only >/dev/null 2>&1; rc=$?
  if (( rc == 1 )); then echo "land-lock: REFUSED before the lock: master is RED (prepush-guard --red-only); only a fix may land (PREPUSH_RED_MASTER=fix)" >&2; return 4; fi
  (( rc == 0 )) || { echo "land-lock: REFUSED before the lock: the guard's red check could not run (exit $rc)" >&2; return 2; }
  fi
  stale=$(list_stale) || { echo "land-lock: REFUSED before the lock: $guard --list-stale failed" >&2; return 2; }
  pf_stale=$stale
  if [[ -n "$stale" && "$refresh" == 1 ]]; then
    for s in $stale; do
      echo "land-lock: preflight refresh (outside the lock): $s" >&2
      pf_refreshed="$pf_refreshed $s"
      bash "$runsuite" "$s" >&2 || { echo "land-lock: REFUSED before the lock: refresh of $s failed" >&2; return 8; }
    done
    stale=$(list_stale) || return 2
    pf_stale=$stale
  fi
  if [[ -n "$stale" ]]; then
    echo "land-lock: REFUSED before the lock: $(printf '%s\n' "$stale" | wc -l | tr -d ' ') suite(s) have no fresh passing stamp (re-run with --refresh, or: bash scripts/run-suite.sh <suite>):" >&2
    # shellcheck disable=SC2086
    printf '  %s\n' $stale >&2
    return 3
  fi
  echo "land-lock: preflight ok (master ${pre_tip:0:8})" >&2
  return 0
}

weights_invalid() { # 0 (and says why) when the weights table exists and breaks the ONE rule of scripts/weights-validate.py (the awk block is byte-identical to evidence-record.sh's and prepush-guard.sh's, pinned by selftest-weights-refresh-selftest.sh)
  [[ -f "$weights" ]] || return 1
  LC_ALL=C awk -v wf="$weights" '
    # weights-awk:begin (byte-identical in evidence-record.sh, prepush-guard.sh and land-lock.sh; the rule of scripts/weights-validate.py, pinned by selftest-weights-refresh-selftest.sh; run it under LC_ALL=C)
    function wrow(l,   f) { # 0 skipped, 1 a valid row (wsuite, wval), 2 refused: TAB and printable ASCII only (CR, NEL, U+2028, non-ASCII refused even in a comment), `suite<TAB>seconds`, 1 <= seconds <= 1e300
      if (l ~ /[^\t -~]/) return 2
      if (l ~ /^[ \t]*(#|$)/) return 0
      if (split(l, f, "\t") != 2 || f[1] == "" || f[2] !~ /^[0-9]+(\.[0-9]+)?$/ || f[2] + 0 < 1 || f[2] + 0 > 1e300) return 2
      wsuite = f[1]; wval = f[2] + 0; return 1
    }
    function wload(wf,   l, r, v, n) { # fills w[suite]; 0 ok, 2 refused (wbad says why, wline the row): a file with no row at all, or unreadable, is refused
      n = 0
      while ((r = (getline l < wf)) > 0) { v = wrow(l); if (v == 2) { wbad = "malformed row"; wline = l; close(wf); return 2 } if (v == 1) { n++; w[wsuite] = wval } }
      close(wf)
      if (r < 0) { wbad = "cannot read"; return 2 }
      if (n == 0) { wbad = "no weight row (an empty or comment-only file is refused)"; return 2 }
      return 0
    }
    # weights-awk:end
    BEGIN { if (wload(wf)) { print "land-lock: " wf ": " wbad (wline != "" ? ": " wline : "") " (same rule as scripts/weights-validate.py)" > "/dev/stderr"; exit 2 } }' && return 1
  return 0
}
stale_weight() { # sum of the weights of the given suites; "unknown" when one has no row, or when the weights table is invalid (a bad row refuses the inside refresh)
  local s w nsum sum=0
  if weights_invalid; then echo unknown; return; fi
  for s in "$@"; do
    w=$(awk -F'\t' -v s="$s" '$1==s {print $2; exit}' "$weights" 2>/dev/null)
    [[ "$w" =~ ^[0-9]+([.][0-9]+)?$ ]] || { echo unknown; return; }
    nsum=$(awk -v a="$sum" -v b="$w" 'BEGIN {printf "%d", a + b + 0.999}'); sum=$nsum   # round up
  done
  echo "$sum"
}
refresh_inside() { # run the suites inside the lock; 0 ok, 8 a suite failed, 9 past LAND_LOCK_MAX_HOLD_S (hold cap)
  local s r0; r0=$(now); rf_out=inside
  for s in "$@"; do
    if (( $(now) - t0 >= max_hold )); then rf_out=maxhold; rf_s=$(( $(now) - r0 )); echo "land-lock: hold cap ${max_hold}s reached during the inside refresh; releasing" >&2; return 9; fi   # MUT:holdcap-before
    echo "land-lock: inside refresh: $s" >&2
    in_refreshed="$in_refreshed $s"
    bash "$runsuite" "$s" >&2 || { rf_out=failed; rf_s=$(( $(now) - r0 )); echo "land-lock: inside refresh of $s failed" >&2; return 8; }
  done
  rf_s=$(( $(now) - r0 ))
  if (( $(now) - t0 > max_hold )); then rf_out=maxhold; echo "land-lock: hold cap ${max_hold}s exceeded by the inside refresh; releasing" >&2; return 9; fi   # MUT:holdcap-after
  return 0
}

# ---- the lock ---------------------------------------------------------------------------------------------------------------------
create() { ( set -C; echo "$me" > "$lock" ) 2>/dev/null; }
acquire() {
  local owner pid since warned=0
  t_req=$(now); waited=0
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
  t0=$(now); held=1; outcome=""; in_refreshed=""; in_stale=""; outf=$(umask 077; mktemp "${dir%/}/.land-lock-out.XXXXXX") || outf=""; od=$(mktemp -d "${TMPDIR:-/tmp}/land-lock.XXXXXX") || od=""
  echo "land-lock: acquired after ${waited}s ($me)" >&2
}

pre_tip=none
if (( refresh_only )); then preflight_checks; exit $?; fi   # MUT:refreshonly
while :; do
  round=$((round + 1))
  if (( round > max_rounds )); then echo "land-lock: REFUSED: $max_rounds rounds of preflight + lock ended stale (master keeps moving); retry later" >&2; refuse 6 "stale-after-${max_rounds}-rounds"; fi
  if [[ "${LAND_LOCK_PREFLIGHT:-on}" != off ]]; then
    preflight || exit $?   # MUT:nopreflight
  fi
  acquire
  if [[ "${LAND_LOCK_PREFLIGHT:-on}" != off ]]; then
    # shellcheck disable=SC2086
    git fetch -q $remote >/dev/null 2>&1
    cur=$(git rev-parse -q --verify "$mref" 2>/dev/null || echo none); acq_sha=$cur
    if [[ "$cur" != "$pre_tip" ]]; then
      echo "land-lock: master moved since the preflight (${pre_tip:0:8} -> ${cur:0:8}); re-merging inside the lock" >&2
      if ! merge_master; then outcome="conflict"; cause=merge-conflict; echo "land-lock: merge conflict inside the lock; released, resolve outside" >&2; exit 5; fi
      acq_sha=$(git rev-parse -q --verify "$mref" 2>/dev/null || echo none)
      stale=$(list_stale) || { outcome="guard-unreadable"; cause="guard-unreadable"; exit 2; }
      in_stale=$stale
      if [[ -n "$stale" ]]; then
        wsum=$(stale_weight $stale)
        if [[ "$wsum" =~ ^[0-9]+$ ]] && (( wsum <= inside_cap )); then   # MUT:insidecap
          echo "land-lock: master moved and made suite(s) stale (weight ${wsum}s <= ${inside_cap}s); refreshing INSIDE the lock: $(echo $stale)" >&2
          refresh_inside $stale; rc=$?
          if (( rc == 8 )); then outcome="refresh-failed"; cause="refresh-failed"; exit 8; fi
          if (( rc == 9 )); then do_release "retry-maxhold"; rf_out=none; rf_s=0; continue; fi
          stale=$(list_stale) || { outcome="guard-unreadable"; cause="guard-unreadable"; exit 2; }
        else
          rf_out=over-cap
        fi
        if [[ -n "$stale" ]]; then
          echo "land-lock: master moved and made suite(s) stale; releasing to refresh outside: $(echo $stale)" >&2
          do_release "retry-stale"; rf_out=none; rf_s=0
          continue
        fi
      fi
    fi
  fi
  # The command runs in the background + wait so a signal reaches our trap at once (bash defers traps until a foreground child ends).
  # Portable (no /dev/fd, no process substitution): the child writes into two FIFOs inside ONE private mktemp -d (0700, on_exit removes it); a tee per FIFO
  # forwards live to our stdout / stderr and feeds a second FIFO read by scan_cause, so cause words appear while the command runs. No raw output is stored.
  net_try=0
  while :; do
    nl0=0; [[ -n "$outf" ]] && nl0=$(wc -l < "$outf" 2>/dev/null | tr -d ' '); rm -f "$od/fo" "$od/fe" "$od/so" "$od/se" 2>/dev/null
    tpo=""; tpe=""; spo=""; spe=""
    if [[ -n "$outf" && -n "$od" ]] && (umask 077; mkfifo "$od/fo" "$od/fe" "$od/so" "$od/se") 2>/dev/null; then
      scan_cause < "$od/so" & spo=$!
      scan_cause < "$od/se" & spe=$!
      (umask 077; exec tee "$od/so" < "$od/fo") & tpo=$!
      (umask 077; exec tee "$od/se" < "$od/fe" >&2) & tpe=$!
      "$@" <&0 > "$od/fo" 2> "$od/fe" &
    else "$@" <&0 & fi
    child=$!
    wait "$child"; rc=$?
    if [[ -n "$tpo" ]]; then wait "$tpo" "$tpe" "$spo" "$spe" 2>/dev/null; fi   # let the tees and scanners drain
    # NETWORK RETRY (2026-12-24: two landings died on a transient ssh timeout / SIGPIPE AFTER a 15-min guard). Whole-command retry, strictly
    # the network class: rc 128 whose output names a connect failure, or rc 141 (SIGPIPE). Never a guard refusal, a rejection or a
    # conflict (those words in the output veto it). Inside the lock master cannot move and the guard's stamps stay fresh, so the
    # re-run guard is fast and the command's own fetch + merge is the re-merge path if the remote did move.
    is_net=0
    if (( rc == 141 )) || { (( rc == 128 )) && tail -n +$((nl0 + 1)) "$outf" 2>/dev/null | grep -qx net-failure; }; then is_net=1; fi
    if (( is_net )) && tail -n +$((nl0 + 1)) "$outf" 2>/dev/null | grep -qxE 'guard-refused|push-failed|merge-conflict'; then is_net=0; fi   # MUT:netveto
    if (( is_net && net_try < net_max )); then
      read -r -a bo <<< "$net_backoff"; w=${bo[$net_try]:-${bo[${#bo[@]}-1]}}; net_try=$((net_try + 1))   # MUT:netretry
      echo "land-lock: network-class failure (rc=$rc); retry $net_try/$net_max in ${w}s inside the lock" >&2
      sleep "$w"; continue
    fi
    if (( is_net )); then echo "land-lock: GIVING UP after $net_max network retries (rc=$rc); the guard stamps are fresh, re-land when the network is back" >&2; fi
    break
  done
  outcome="rc=$rc"
  exit "$rc"
done
