#!/usr/bin/env bash
# ci-status.sh -- what is the pr.yaml conclusion for a sha, without every agent polling the GitHub API.
#
# Usage: ci-status.sh conclusion <sha>             one word: success|failure|cancelled|...|pending|unknown
#        ci-status.sh wait <sha> [--timeout S]     block (reading the cache, never the API faster than the TTL) until concluded
#        ci-status.sh failures <sha>               failed jobs + their FAIL lines (cached per run id: a finished run's logs never change)
#        A run concluded `timed_out`, or `cancelled` with no NEWER run on a descendant head, answers `failure` (a timeout is red);
#        only a run superseded through the concurrency group stays `cancelled`.
# Exit:  0 success, 1 concluded but not success, 2 pending, 3 no run for the sha, 124 wait timed out, 64 usage.
# <sha> is a commit; the run is the newest whose head IS the sha, else the newest whose head CONTAINS it
# (git merge-base --is-ancestor, local).
# A green answer through a containing head proves that tree, not the sha alone: `python3 -I scripts/ci-verified-by.py verdict <sha>` says
# OWN-GREEN / OWN-RED / VERIFIED-BY <descendant> / UNVERIFIED (a landing report names which).
#
# One cache for every caller on the host: CI_STATUS_CACHE_DIR (default ${TMPDIR:-/tmp}/ci-status-cache-<uid>) holds the
# workflow's run list, its ETag and the time of the last fetch. A refresh happens at most once per CI_STATUS_TTL (60 s) across
# ALL concurrent callers: the fetcher holds an atomic lock (noclobber create, owner pid; a lock whose pid is dead is
# reclaimed), everyone else reads the cache. The fetch is a conditional `gh api` request (If-None-Match): a 304 does not
# count against the rate limit. The remaining budget is printed to stderr on every call.
# Env: CI_STATUS_REPO (owner/name; default parsed from `git remote get-url origin`), CI_STATUS_WORKFLOW (pr.yaml),
#      CI_STATUS_TTL (60), CI_STATUS_LOCK_WAIT (30, seconds a caller waits for a lock holder when it has no cache),
#      CI_STATUS_CLOCK (test hook: a file holding the epoch to use as "now"), CI_STATUS_POLL (wait's sleep; default TTL).
set -uo pipefail

TTL=${CI_STATUS_TTL:-60}
WF=${CI_STATUS_WORKFLOW:-pr.yaml}
LOCK_WAIT=${CI_STATUS_LOCK_WAIT:-30}
POLL=${CI_STATUS_POLL:-$TTL}
CACHE=${CI_STATUS_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/ci-status}
umask 077

die() { echo "ci-status: $*" >&2; exit 64; }

# num <text>: true only for a non-empty string of digits. EVERY value read from a file or the environment goes through it
# before arithmetic: bash evaluates `a[$(cmd)]` in $(( )) as a command substitution.
num() { case $1 in ''|*[!0-9]*) return 1 ;; esac; } # MUT:nodigits
num "$TTL" || die "CI_STATUS_TTL must be seconds"
num "$LOCK_WAIT" || die "CI_STATUS_LOCK_WAIT must be seconds"
case $POLL in ''|*[!0-9.]*) die "CI_STATUS_POLL must be a number" ;; esac

# stat_of <fmt-gnu> <fmt-bsd> <path>: GNU first (BSD `stat -c` fails), then BSD
stat_of() { stat -c "$1" "$3" 2>/dev/null || stat -f "$2" "$3" 2>/dev/null; }
mkdir -p "$CACHE" 2>/dev/null
[ -d "$CACHE" ] || die "cannot create $CACHE"
[ ! -L "$CACHE" ] || die "$CACHE is a symlink: refusing"
[ "$(stat_of %u %u "$CACHE")" = "$(id -u)" ] || die "$CACHE is not owned by you: refusing" # MUT:noowner
[ "$(stat_of %a %Lp "$CACHE")" = 700 ] || die "$CACHE is not mode 700: refusing"

# put <file> <text>: atomic replace, so a concurrent reader never sees a half-written value
put() { local t; t=$(mktemp "$CACHE/put.XXXXXX") && printf '%s\n' "$2" >"$t" && mv -f "$t" "$1"; }

now() {
  local n
  if [ -n "${CI_STATUS_CLOCK:-}" ]; then n=$(cat "$CI_STATUS_CLOCK" 2>/dev/null); else n=$(date +%s); fi
  num "$n" || die "the clock is not a number"
  printf '%s' "$n"
}

repo() {
  if [ -n "${CI_STATUS_REPO:-}" ]; then printf '%s' "$CI_STATUS_REPO"; return; fi
  local u; u=$(git remote get-url origin 2>/dev/null) || die "no CI_STATUS_REPO and no git origin"
  u=${u%.git}; u=${u#*github.com[:/]}
  printf '%s' "$u"
}

# api <path> [etag]: GET through `gh api --include`. Sets A_STATUS, A_ETAG, A_BODY (file); records the rate budget.
A_STATUS='' A_ETAG='' A_BODY=''
api() {
  local path=$1 etag=${2:-} raw hdr args
  raw=$(mktemp "$CACHE/raw.XXXXXX") || return 1
  A_BODY=$(mktemp "$CACHE/body.XXXXXX")
  args=(api --include)
  [ -n "$etag" ] && args+=(-H "If-None-Match: $etag") # MUT:noetag
  args+=("$path")
  gh "${args[@]}" >"$raw" 2>/dev/null </dev/null
  tr -d '\r' <"$raw" | sed '1,/^$/d' >"$A_BODY"
  hdr=$(tr -d '\r' <"$raw" | sed '/^$/q')
  rm -f "$raw"
  A_STATUS=$(printf '%s\n' "$hdr" | awk 'NR==1{print $2}')
  A_ETAG=$(printf '%s\n' "$hdr" | awk -F': ' 'tolower($1)=="etag"{print $2; exit}')
  local rem; rem=$(printf '%s\n' "$hdr" | awk -F': ' 'tolower($1)=="x-ratelimit-remaining"{print $2; exit}')
  [ -n "$rem" ] && put "$CACHE/rate" "$rem"
  [ -n "$A_STATUS" ]
}

lock_owner_dead() {
  local o; o=$(cat "$CACHE/lock" 2>/dev/null || true)
  num "$o" && ! kill -0 "$o" 2>/dev/null
}

acquire() {
  if ( set -C; echo "$$" >"$CACHE/lock" ) 2>/dev/null; then return 0; fi # MUT:nolock
  if lock_owner_dead; then rm -f "$CACHE/lock"; ( set -C; echo "$$" >"$CACHE/lock" ) 2>/dev/null && return 0; fi # MUT:noreclaim
  return 1
}

fresh() {
  local t; t=$(cat "$CACHE/stamp" 2>/dev/null) || return 1
  num "$t" || return 1
  [ $(( $(now) - t )) -lt "$TTL" ] # MUT:nottl
}

fetch_runs() {
  local etag=""; [ -s "$CACHE/runs.json" ] && etag=$(cat "$CACHE/etag" 2>/dev/null || true)
  if api "repos/$(repo)/actions/workflows/$WF/runs?per_page=100" "$etag"; then
    case $A_STATUS in
      200) mv -f "$A_BODY" "$CACHE/runs.json"; put "$CACHE/etag" "$A_ETAG"; put "$CACHE/last" "fetched 200" ;;
      304) rm -f "$A_BODY"; put "$CACHE/last" "fetched 304" ;;
      *) rm -f "$A_BODY"; put "$CACHE/last" "fetch failed: HTTP $A_STATUS" ;;
    esac
  else
    rm -f "$A_BODY"; put "$CACHE/last" "fetch failed: no response"
  fi
  put "$CACHE/stamp" "$(now)" # a failed fetch also backs off a TTL: the budget is the scarce thing
}

refresh() {
  fresh && return 0
  local waited=0
  while :; do
    if acquire; then
      if ! fresh; then fetch_runs; fi
      rm -f "$CACHE/lock"
      return 0
    fi
    # someone else is fetching: with a cache, use it; without one, wait for the holder
    [ -s "$CACHE/runs.json" ] && return 0
    [ "$waited" -ge $((LOCK_WAIT * 5)) ] && { echo "ci-status: no cache and lock held for ${LOCK_WAIT}s" >&2; return 1; }
    sleep 0.2; waited=$((waited + 1)) # laps of 0.2 s
  done
}

report_rate() {
  local r a="n/a" l st; r=$(cat "$CACHE/rate" 2>/dev/null || echo unknown)
  num "$r" || r=unknown
  st=$(cat "$CACHE/stamp" 2>/dev/null); num "$st" && a=$(( $(now) - st ))
  l=$(cat "$CACHE/last" 2>/dev/null | tr -cd '[:print:]' | cut -c1-80 || true); [ -n "$l" ] || l="no fetch yet"
  echo "ci-status: rate remaining $r; cache age ${a}s; last $l" >&2
}

# find_run <sha>: prints "<id> <status> <conclusion>" or nothing
find_run() {
  local sha=$1 f="$CACHE/runs.json" row heads h
  [ -s "$f" ] || return 0
  row=$(jq -r --arg s "$sha" '[.workflow_runs[]? | select(.head_sha | startswith($s))][0] // empty | "\(.id) \(.status) \(.conclusion // "-")"' "$f" 2>/dev/null)
  if [ -z "$row" ]; then
    heads=$(jq -r '.workflow_runs[]? | .head_sha' "$f" 2>/dev/null | awk '!s[$0]++' | head -30)
    for h in $heads; do
      if git merge-base --is-ancestor "$sha" "$h" 2>/dev/null; then
        row=$(jq -r --arg h "$h" '[.workflow_runs[] | select(.head_sha==$h)][0] | "\(.id) \(.status) \(.conclusion // "-")"' "$f")
        break
      fi
    done
  fi
  printf '%s' "$row"
}

# superseded <run-id>: true when a NEWER run (higher id) exists on a head that is a strict descendant of this run's head, i.e. the
# run was cancelled by the concurrency group because a later master push replaced it. A cancelled run with no such successor
# was cancelled by something else (a job timeout, a human): that is a failure (2026-12-24: master run 51609334946 hit a 10-min job
# timeout, concluded `cancelled`, and the guard let pushes land on it).
superseded() {
  local id=$1 f="$CACHE/runs.json" h nh
  num "$id" || return 1
  h=$(jq -r --argjson i "$id" '[.workflow_runs[]? | select(.id==$i)][0].head_sha // empty' "$f" 2>/dev/null)
  [ -n "$h" ] || return 1
  for nh in $(jq -r --argjson i "$id" '.workflow_runs[]? | select(.id > $i) | .head_sha' "$f" 2>/dev/null | awk '!s[$0]++'); do
    [ "$nh" != "$h" ] || continue
    git merge-base --is-ancestor "$h" "$nh" 2>/dev/null && return 0 # MUT:supernever
  done
  return 1
}

verdict() { # from "<id> <status> <conclusion>": print the word, return the exit code
  local row=$1 st co id
  [ -n "$row" ] || { echo unknown; return 3; }
  id=$(echo "$row" | awk '{print $1}'); st=$(echo "$row" | awk '{print $2}'); co=$(echo "$row" | awk '{print $3}')
  if [ "$st" != completed ]; then echo pending; return 2; fi
  case $co in
    timed_out) co=failure ;; # MUT:notimedout
    cancelled) superseded "$id" || co=failure ;; # MUT:nocancelred
  esac
  echo "$co"; [ "$co" = success ] && return 0; return 1
}

cmd_conclusion() { refresh; report_rate; verdict "$(find_run "$1")"; }

cmd_wait() {
  local sha=$1 timeout=${2:-3600} t0 rc row word
  t0=$(now)
  while :; do
    refresh; report_rate
    row=$(find_run "$sha")
    word=$(verdict "$row"); rc=$?
    case $rc in 0|1) echo "$word"; return "$rc" ;; esac
    [ $(( $(now) - t0 )) -ge "$timeout" ] && { echo "ci-status: timed out after ${timeout}s" >&2; return 124; }
    sleep "$POLL"
  done
}

FTMP="" # the failures temp in flight: an interrupt must not leave it behind
trap '[ -z "$FTMP" ] || rm -f -- "$FTMP"' EXIT
# Signal traps are installed ONLY while cmd_failures holds a temp (fail_traps_on .. fail_traps_off): every other
# subcommand keeps the shell's default signal behaviour. The handler cleans up, then re-raises the signal with its
# default disposition so the exit code stays 143 / 130 / 129.
FPREV=""
fail_sig() { rm -f -- "$FTMP"; FTMP=""; trap - "$1"; kill -"$1" $$; }
fail_traps_on() {
  FPREV=$(trap -p INT TERM HUP)
  trap 'fail_sig INT' INT; trap 'fail_sig TERM' TERM; trap 'fail_sig HUP' HUP
}
fail_traps_off() { trap - INT TERM HUP; [ -z "$FPREV" ] || eval "$FPREV"; FPREV=""; }
cmd_failures() {
  local sha=$1 row id st co out jobs name jid tmp
  refresh; report_rate
  row=$(find_run "$sha"); [ -n "$row" ] || { echo "no $WF run for $sha"; return 3; }
  read -r id st co <<<"$row"
  num "$id" || { echo "ci-status: run id is not a number" >&2; return 1; }
  [ "$st" = completed ] || { echo "run $id not completed ($st)"; return 2; }
  [ "$co" = success ] && { echo "run $id succeeded: no failures"; return 0; }
  out="$CACHE/failures-$id.txt"
  if [ ! -s "$out" ]; then # MUT:nofailcache
    jobs=""; local pg=1 more
    while [ "$pg" -le 10 ]; do # a run can hold more than 100 jobs: page until a short page
      api "repos/$(repo)/actions/runs/$id/jobs?per_page=100&page=$pg" || { echo "ci-status: jobs fetch failed" >&2; return 1; }
      [ "$A_STATUS" = 200 ] || { rm -f "$A_BODY"; echo "ci-status: jobs HTTP $A_STATUS" >&2; return 1; }
      jobs="$jobs$(jq -r '.jobs[] | select(.conclusion=="failure" or .conclusion=="timed_out") | "\(.id)\t\(.name)"' "$A_BODY")
"
      more=$(jq -r '(.jobs | length)' "$A_BODY"); rm -f "$A_BODY"
      [ "$more" -ge 100 ] || break # MUT:nopaging
      pg=$((pg + 1))
    done
    tmp=$(mktemp "$CACHE/.failures-$id.XXXXXX") || { echo "ci-status: cannot create a temp file" >&2; return 1; } # unpredictable name, O_EXCL: a planted symlink is never followed
    FTMP=$tmp; fail_traps_on
    while IFS=$'\t' read -r jid name; do
      [ -n "$jid" ] || continue
      echo "== job $name ($jid)" >>"$tmp"
      if api "repos/$(repo)/actions/jobs/$jid/logs" && [ "$A_STATUS" = 200 ]; then
        { grep -E 'FAIL' "$A_BODY" | head -40; } >>"$tmp" || true
      else
        echo "(log unavailable: HTTP ${A_STATUS:-none})" >>"$tmp"
      fi
      rm -f "$A_BODY"
    done <<<"$jobs"
    # no failed job listed: say so but do not cache it (the jobs may not all be reported yet)
    [ -s "$tmp" ] || { rm -f -- "$tmp"; FTMP=""; fail_traps_off; echo "run $id concluded $co with no failed job listed"; return 1; }
    mv -f -- "$tmp" "$out" || { rm -f -- "$tmp"; FTMP=""; fail_traps_off; return 1; }
    FTMP=""; fail_traps_off
  fi
  echo "run $id concluded $co"; cat "$out"
  return 1
}

[ $# -ge 2 ] || die "usage: ci-status.sh conclusion|wait|failures <sha> [--timeout S]"
mode=$1; sha=$2; shift 2
timeout=3600
if [ "${1:-}" = --timeout ]; then timeout=${2:-}; case $timeout in ''|*[!0-9]*) die "--timeout needs seconds";; esac; fi
now >/dev/null # a bad CI_STATUS_CLOCK dies here, before any arithmetic
command -v jq >/dev/null || die "jq is required"
command -v gh >/dev/null || die "gh is required"
case $mode in
  conclusion) cmd_conclusion "$sha" ;;
  wait) cmd_wait "$sha" "$timeout" ;;
  failures) cmd_failures "$sha" ;;
  *) die "unknown mode $mode" ;;
esac
