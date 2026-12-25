#!/usr/bin/env bash
# ci-status-selftest.sh -- proves scripts/ci-status.sh keeps ~10 agents under the GitHub rate limit.
#
# Hermetic: a fake `gh` on PATH serves a workflow-run list (with an ETag and a 304 path), a job list and a job log, and
# COUNTS every call it receives. Time is a clock file (CI_STATUS_CLOCK), so "5 minutes" costs about two real seconds.
# Cases: 20 concurrent waiters over 5 simulated minutes make <= 6 API calls; a repeat after the TTL is a 304 (conditional
# request, ETag sent); a completed run's logs are fetched once; a stale lock (dead pid) is reclaimed and a live one is
# respected; a sha contained in a run's head resolves to that run.
#
# Usage: ci-status-selftest.sh [--mutations]
#   --mutations  apply ONE mutation at a time to a scratch COPY of the subject (the lines carrying `# MUT:<id>`) and
#                require the suite to go RED. Prints one RED/GREEN line each; exit 1 on any GREEN.
# Env:   CI_STATUS_SUBJECT  script under test (default ../ci-status.sh)
# Output: "N ok, M failed" then "gate-count: N". Exit 0 all ok, 1 any failure.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail
case ${BASH_SOURCE[0]} in */*) here=$(cd "${BASH_SOURCE[0]%/*}" && pwd) ;; *) here=$(pwd) ;; esac
subject=${CI_STATUS_SUBJECT:-$here/../ci-status.sh}
SELF="$here/${BASH_SOURCE[0]##*/}"
[ -r "$subject" ] || { echo "no subject at $subject" >&2; exit 2; }

# default run: prove ONE mutation (the helper below, restricted by MUT_ONLY); MUT_INNER stops the mutated run recursing
if [ -z "${MUT_INNER:-}" ] && [ "${1:-}" != --mutations ]; then MUT_INNER=1 MUT_ONLY=noowner bash "$SELF" --mutations || { echo "FAIL: default-run mutation noowner not caught"; exit 1; }; fi
if [ "${1:-}" = --mutations ]; then
  W=$(mktemp -d "${TMPDIR:-/tmp}/cistatus-mut.XXXXXX"); trap 'rm -rf "$W"' EXIT
  green=0; red=0
  for m in nolock nottl noetag nofailcache noreclaim noowner nodigits nopaging notimedout nocancelred supernever; do
    [ -n "${MUT_ONLY:-}" ] && [ "$m" != "$MUT_ONLY" ] && continue
    cp "$subject" "$W/s.sh"
    case $m in
      nolock) sed "/MUT:nolock/s/^.*\$/  return 0 # mutated/" "$subject" >"$W/s.sh" ;;
      nottl) sed "/MUT:nottl/s/^.*\$/  false # mutated/" "$subject" >"$W/s.sh" ;;
      noetag) sed "/MUT:noetag/s/^.*\$/  : # mutated/" "$subject" >"$W/s.sh" ;;
      nofailcache) sed "/MUT:nofailcache/s/^.*\$/  if true; then # mutated/" "$subject" >"$W/s.sh" ;;
      nopaging) sed "/MUT:nopaging/s/^.*\$/      break # mutated/" "$subject" >"$W/s.sh" ;;
      noowner) sed "/MUT:noowner/s/^.*\$/: # mutated/" "$subject" >"$W/s.sh" ;;
      nodigits) sed "/MUT:nodigits/s/^.*\$/num() { return 0; } # mutated/" "$subject" >"$W/s.sh" ;;
      notimedout) sed "/MUT:notimedout/s/^.*\$/    timed_out) : ;; # mutated/" "$subject" >"$W/s.sh" ;;
      nocancelred) sed "/MUT:nocancelred/s/^.*\$/    cancelled) : ;; # mutated/" "$subject" >"$W/s.sh" ;;
      supernever) sed "/MUT:supernever/s/^.*\$/    false # mutated/" "$subject" >"$W/s.sh" ;;
      noreclaim) sed "/MUT:noreclaim/s/^.*\$/  : # mutated/" "$subject" >"$W/s.sh" ;;
    esac
    cmp -s "$subject" "$W/s.sh" && { echo "UNAPPLIED $m"; green=$((green + 1)); continue; }
    chmod +x "$W/s.sh"
    out=$(CI_STATUS_SUBJECT="$W/s.sh" bash "$SELF" 2>&1); rc=$?
    if [ "$rc" -ne 0 ]; then red=$((red + 1)); echo "RED   $m: $(printf '%s\n' "$out" | grep -m1 '^FAIL')"
    echo "MUTATION-RED: $m"
    else green=$((green + 1)); echo "GREEN $m (the suite did not notice)"; fi
  done
  echo "$red RED, $green not RED"
  [ "$green" -eq 0 ]; exit $?
fi

T=$(mktemp -d "${TMPDIR:-/tmp}/cistatus-st.XXXXXX"); trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$T"' EXIT
pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "ok:   $1"; }
bad()  { fail=$((fail + 1)); echo "FAIL: $1"; }
[ -n "${MUT_INNER:-}" ] && bad() { echo "FAIL: $1"; exit 1; } # default-run mutation: stop at the first case that kills it, do not run the whole suite
eq()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }
le()   { if [ "$2" -le "$3" ]; then ok "$1 ($2 <= $3)"; else bad "$1 (got $2, want <= $3)"; fi; }
ge()   { if [ "$2" -ge "$3" ]; then ok "$1 ($2 >= $3)"; else bad "$1 (got $2, want >= $3)"; fi; }

# ---- the fake gh: `gh api --include [-H "If-None-Match: E"] <path>`; state in $FAKE/{run,rate}; every call logged to $FAKE/calls
mkdir -p "$T/bin"
cat >"$T/bin/gh" <<'GH'
#!/usr/bin/env bash
F=${FAKE:?}; etag=""; path=""
[ "$1" = api ] || exit 9; shift
while [ $# -gt 0 ]; do
  case $1 in
    --include) ;;
    -H) case $2 in "If-None-Match: "*) etag=${2#If-None-Match: } ;; esac; shift ;;
    *) path=$1 ;;
  esac; shift
done
sleep 0.05 # a real call takes time: a missing lock shows as overlapping fetches
read -r status conclusion tag head <"$F/run"
rem=$(cat "$F/rate"); hdr() { printf 'HTTP/2.0 %s\r\netag: %s\r\nx-ratelimit-remaining: %s\r\n\r\n' "$1" "${2:-}" "$rem"; }
case $path in
  repos/o/r/actions/workflows/*/runs*)
    if [ -n "$etag" ] && [ "$etag" = "\"$tag\"" ]; then echo "runs 304" >>"$F/calls"; hdr "304 Not Modified" "\"$tag\""; exit 0; fi
    echo "runs 200" >>"$F/calls"; echo $((rem - 1)) >"$F/rate"; rem=$((rem - 1))
    hdr "200 OK" "\"$tag\""
    printf '{"workflow_runs":[{"id":77,"head_sha":"%s","status":"%s","conclusion":%s}]}\n' "$head" "$status" \
      "$( [ "$conclusion" = null ] && echo null || echo "\"$conclusion\"" )" ;;
  repos/o/r/actions/runs/77/jobs*page=1)
    if [ -f "$F/paged" ]; then
      echo "jobs 200" >>"$F/calls"; hdr "200 OK"
      printf '{"jobs":['; for n in $(seq 1 99); do printf '{"id":%s,"name":"j%s","conclusion":"success"},' "$n" "$n"; done
      printf '{"id":100,"name":"j100","conclusion":"success"}]}\n'; exit 0
    fi
    echo "jobs 200" >>"$F/calls"; hdr "200 OK"
    echo '{"jobs":[{"id":901,"name":"unit","conclusion":"failure"},{"id":902,"name":"lint","conclusion":"success"}]}' ;;
  repos/o/r/actions/runs/77/jobs*page=2)
    echo "jobs 200" >>"$F/calls"; hdr "200 OK"
    echo '{"jobs":[{"id":901,"name":"gates","conclusion":"failure"}]}' ;;
  repos/o/r/actions/runs/77/jobs*)
    echo "jobs 200" >>"$F/calls"; hdr "200 OK"
    echo '{"jobs":[{"id":901,"name":"unit","conclusion":"failure"},{"id":902,"name":"lint","conclusion":"success"}]}' ;;
  repos/o/r/actions/jobs/901/logs)
    echo "logs 200" >>"$F/calls"; hdr "200 OK"
    printf '2026-12-12T00:00:01Z ok  pkg/a\n2026-12-12T00:00:02Z --- FAIL: TestBoom (0.01s)\n2026-12-12T00:00:03Z FAIL\n' ;;
  *) echo "other $path" >>"$F/calls"; hdr "404 Not Found" ;;
esac
GH
chmod +x "$T/bin/gh"

# (the clock is replaced atomically, like the real cache files: a half-written clock is a harness bug, not the subject's)
# fresh world: $F fake state, $C cache, $K clock
newworld() {
  rm -rf "$T/w"; mkdir -p "$T/w"
  F=$T/w/fake; C=$T/w/cache; K=$T/w/clock; mkdir -p "$F"
  echo "in_progress null v1 aaaaaaaa" >"$F/run"; echo 4000 >"$F/rate"; : >"$F/calls"; echo 1000 >"$K"
  export FAKE=$F CI_STATUS_CACHE_DIR=$C CI_STATUS_CLOCK=$K CI_STATUS_REPO=o/r CI_STATUS_TTL=60 PATH="$T/bin:$PATH"
}
calls() { grep -c "^$1" "$F/calls" 2>/dev/null || true; }
S() { bash "$subject" "$@"; }

# ---- 1. 20 concurrent waiters, 5 simulated minutes: at most 6 API calls (one per 60 s), all see the conclusion
t_concurrent_waiters() {
  newworld
  export CI_STATUS_POLL=0.02
  local pids="" i; mkdir -p "$T/w/out"
  for i in $(seq 1 20); do S wait aaaaaaaa --timeout 600 >"$T/w/out/$i" 2>/dev/null & pids="$pids $!"; done
  local t=1000 n lap=0
  local p up
  while :; do
    up=0; for p in $pids; do kill -0 "$p" 2>/dev/null && up=1; done   # sampled BEFORE the count: a waiter that exits after it is seen by the count
    n=0; for i in $(seq 1 20); do [ -s "$T/w/out/$i" ] && n=$((n + 1)); done
    [ $n -eq 20 ] && break
    [ $up -eq 0 ] && break   # every waiter is gone: nothing more will be written
    # the clock stops at 1500 (inside every waiter's timeout) and the driver waits in REAL time for slow waiters
    if [ $t -lt 1500 ]; then sleep 0.03; t=$((t + 5)); echo $t >"$K.n"; mv -f "$K.n" "$K"; else sleep 0.1; lap=$((lap + 1)); [ $lap -gt 150 ] && break; fi
    [ $t -eq 1290 ] && echo "completed success v2 aaaaaaaa" >"$F/run"
  done
  for p in $pids; do pkill -P "$p" 2>/dev/null; kill "$p" 2>/dev/null; done; wait 2>/dev/null
  n=0; for i in $(seq 1 20); do [ "$(cat "$T/w/out/$i" 2>/dev/null)" = success ] && n=$((n + 1)); done
  eq "20 waiters all got 'success'" "$n" 20
  [ "$n" -eq 20 ] || { echo "  outputs: $(cat "$T"/w/out/* 2>/dev/null | sort | uniq -c | tr '\n' ' ') clock=$(cat "$K") calls: $(sort "$F/calls" | uniq -c | tr '\n' ' ')"; }
  local c; c=$(( $(calls runs) ))
  le "20 waiters over 5 simulated minutes: API calls" "$c" 6
  ge "the cache did refresh at least twice (not vacuous)" "$c" 2
  unset CI_STATUS_POLL
}

# ---- 2. after the TTL a refresh is a conditional request answered 304 (does not count against the limit)
t_etag_304() {
  newworld
  local o; o=$(S conclusion aaaaaaaa 2>/dev/null); eq "in-progress run reads pending" "$o" pending
  echo 1030 >"$K"; S conclusion aaaaaaaa >/dev/null 2>&1
  eq "inside the TTL: no second call" "$(calls runs)" 1
  echo 1100 >"$K"; o=$(S conclusion aaaaaaaa 2>/dev/null)
  eq "after the TTL: one conditional call, a 304" "$(calls 'runs 304')" 1
  eq "a 304 keeps the cached answer" "$o" pending
  eq "a 304 spent no budget" "$(cat "$F/rate")" 3999
  echo "completed success v2 aaaaaaaa" >"$F/run"; echo 1200 >"$K"; o=$(S conclusion aaaaaaaa 2>/dev/null)
  eq "a changed ETag is a 200 with the new conclusion" "$o" success
  local err; err=$(S conclusion aaaaaaaa 2>&1 >/dev/null)
  if [[ $err == *'rate remaining 3998'* ]]; then ok "the remaining budget is printed"; else bad "the remaining budget is printed"; fi
}

# ---- 3. a finished run's failures: jobs and logs fetched ONCE, then served from the per-run cache
t_failures_cached() {
  newworld
  echo "completed failure v2 aaaaaaaa" >"$F/run"
  local o1 o2 rc
  o1=$(S failures aaaaaaaa 2>/dev/null); rc=$?
  eq "failures exits 1 on a failed run" "$rc" 1
  case $o1 in *"job unit"*"FAIL: TestBoom"*) ok "failed job and its FAIL line are shown" ;; *) bad "failed job and its FAIL line are shown: $o1" ;; esac
  case $o1 in *lint*) bad "a passing job is not listed" ;; *) ok "a passing job is not listed" ;; esac
  echo 5000 >"$K"; o2=$(S failures aaaaaaaa 2>/dev/null)
  eq "second call (after the TTL) prints the same" "$o2" "$o1"
  eq "the jobs list was fetched once" "$(calls jobs)" 1
  eq "the log was fetched once" "$(calls logs)" 1
}

# ---- 3b. a run with more than 100 jobs: the failed job on page 2 is found
t_failures_paged() {
  newworld; touch "$F/paged"
  echo "completed failure v2 aaaaaaaa" >"$F/run"
  local o; o=$(S failures aaaaaaaa 2>/dev/null)
  case $o in *"job gates"*"FAIL: TestBoom"*) ok "a failed job beyond the first 100 jobs is listed" ;; *) bad "a failed job beyond the first 100 jobs is listed: $o" ;; esac
  eq "two job pages were fetched" "$(calls jobs)" 2
}

# ---- 4. locks: a dead owner is reclaimed, a live owner is respected
t_locks() {
  newworld
  local dead; dead=$(bash -c 'echo $$'); mkdir -p "$C"; chmod 700 "$C"; echo "$dead" >"$C/lock"
  export CI_STATUS_LOCK_WAIT=2
  local o; o=$(S conclusion aaaaaaaa 2>/dev/null)
  eq "a lock owned by a dead pid is reclaimed and the fetch happens" "$o" pending
  if [ ! -e "$C/lock" ]; then ok "the lock is released after the fetch"; else bad "the lock is released after the fetch"; fi
  echo 1500 >"$K"; sleep 30 & local live=$!; echo "$live" >"$C/lock"
  S conclusion aaaaaaaa >/dev/null 2>&1
  eq "a live lock owner: the caller reads the cache, no call" "$(calls runs)" 1
  kill "$live" 2>/dev/null; wait "$live" 2>/dev/null
  unset CI_STATUS_LOCK_WAIT
}

# ---- 5. a sha that is an ancestor of the run's head resolves to that run
t_ancestor() {
  newworld
  local g=$T/w/repo; mkdir -p "$g"
  ( cd "$g" && git init -q && git -c user.email=a@b -c user.name=n commit -q --allow-empty -m one && git -c user.email=a@b -c user.name=n commit -q --allow-empty -m two ) || { bad "git fixture"; return; }
  local c1 c2 o; c1=$(git -C "$g" rev-parse HEAD~1); c2=$(git -C "$g" rev-parse HEAD)
  echo "completed success v2 $c2" >"$F/run"
  o=$(cd "$g" && S conclusion "$c1" 2>/dev/null); eq "an ancestor of the run's head resolves to its run" "$o" success
  o=$(cd "$g" && S conclusion deadbeef 2>/dev/null); rc=$?; eq "an unrelated sha is 'unknown'" "$o" unknown
}

# ---- 6. the cache dir is trusted only when it is yours, not a symlink, mode 700
t_cache_dir() {
  newworld
  local o rc
  mkdir -p "$T/w/real"; chmod 700 "$T/w/real"; ln -s "$T/w/real" "$T/w/link"
  o=$(CI_STATUS_CACHE_DIR="$T/w/link" S conclusion aaaaaaaa 2>&1); rc=$?
  eq "a symlinked cache dir is refused" "$rc" 64
  mkdir -p "$T/w/open"; chmod 777 "$T/w/open"
  o=$(CI_STATUS_CACHE_DIR="$T/w/open" S conclusion aaaaaaaa 2>&1); rc=$?
  eq "a 0777 cache dir is refused" "$rc" 64
  o=$(CI_STATUS_CACHE_DIR=/tmp S conclusion aaaaaaaa 2>&1); rc=$?
  eq "a cache dir owned by someone else (/tmp) is refused" "$rc" 64
  if [[ $o == *refusing* ]]; then ok "the refusal says why"; else bad "the refusal says why: $o"; fi
  # a dir of mode 700, not a symlink, that stat reports as owned by someone else (a shim: a test cannot chown)
  mkdir -p "$T/shim" "$T/w/foreign"; chmod 700 "$T/w/foreign"
  printf '#!/bin/sh\ncase "$*" in *%%u*) echo 4242424 ;; *) exec /usr/bin/stat "$@" ;; esac\n' >"$T/shim/stat"; chmod +x "$T/shim/stat"
  [ -x /usr/bin/stat ] || ln -sf "$(command -v stat)" "$T/shim/realstat"
  o=$(PATH="$T/shim:$PATH" CI_STATUS_CACHE_DIR="$T/w/foreign" S conclusion aaaaaaaa 2>&1); rc=$?
  eq "a mode-700 dir owned by another user is refused" "$rc" 64
  if [[ $o == *"not owned"* ]]; then ok "the owner refusal says so"; else bad "the owner refusal says so: $o"; fi
  o=$(CI_STATUS_CACHE_DIR="$T/w/fresh" S conclusion aaaaaaaa 2>/dev/null)
  eq "a missing cache dir is created (mode 700) and used" "$o" pending
}

# ---- 7. a value in a cache file is data, never an arithmetic expression
t_inject() {
  newworld
  local o; S conclusion aaaaaaaa >/dev/null 2>&1
  printf 'a[$(touch %s/pwned)]\n' "$T/w" >"$C/stamp"
  o=$(S conclusion aaaaaaaa 2>/dev/null)
  [ ! -e "$T/w/pwned" ] && ok "a stamp holding a[\$(cmd)] runs nothing" || bad "a stamp holding a[\$(cmd)] ran a command"
  eq "an invalid stamp is stale: the cache is refetched" "$(calls runs)" 2
  eq "the answer is still right" "$o" pending
  printf 'a[$(touch %s/pwned2)]\n' "$T/w" >"$C/rate"; printf 'a[$(touch %s/pwned3)]\n' "$T/w" >"$C/lock"
  echo 1500 >"$K"; S conclusion aaaaaaaa >/dev/null 2>&1
  [ ! -e "$T/w/pwned2" ] && [ ! -e "$T/w/pwned3" ] && ok "rate and lock files holding an expression run nothing" || bad "rate/lock file ran a command"
  printf 'a[$(touch %s/pwned4)]\n' "$T/w" >"$K"; S conclusion aaaaaaaa >/dev/null 2>&1; eq "an invalid clock refuses" "$?" 64
  [ ! -e "$T/w/pwned4" ] && ok "a clock holding an expression runs nothing" || bad "clock ran a command"
}

# ---- 8. a cancelled run is RED unless a NEWER run on a descendant head superseded it (2026-12-24, master run 51609334946: job timeout -> `cancelled`)
t_cancelled() {
  newworld
  local g=$T/w/repo; mkdir -p "$g"; mkdir -p "$C"; chmod 700 "$C"; echo 1000 >"$C/stamp"
  ( cd "$g" && git init -q && git -c user.email=a@b -c user.name=n commit -q --allow-empty -m one && git -c user.email=a@b -c user.name=n commit -q --allow-empty -m two ) || { bad "git fixture"; return; }
  local c1 c2 o; c1=$(git -C "$g" rev-parse HEAD~1); c2=$(git -C "$g" rev-parse HEAD)
  printf '{"workflow_runs":[{"id":5,"head_sha":"%s","status":"completed","conclusion":"cancelled"}]}\n' "$c2" >"$C/runs.json"
  o=$(cd "$g" && S conclusion "$c2" 2>/dev/null); eq "a cancelled newest run with no newer run (a job timeout) is RED: failure" "$o" failure
  printf '{"workflow_runs":[{"id":6,"head_sha":"%s","status":"completed","conclusion":"timed_out"}]}\n' "$c2" >"$C/runs.json"
  o=$(cd "$g" && S conclusion "$c2" 2>/dev/null); eq "a timed_out run is RED: failure" "$o" failure
  printf '{"workflow_runs":[{"id":8,"head_sha":"%s","status":"in_progress","conclusion":null},{"id":5,"head_sha":"%s","status":"completed","conclusion":"cancelled"}]}\n' "$c2" "$c1" >"$C/runs.json"
  o=$(cd "$g" && S conclusion "$c1" 2>/dev/null); eq "a cancelled run superseded by a newer run on a descendant head stays cancelled (not red)" "$o" cancelled
  printf '{"workflow_runs":[{"id":3,"head_sha":"%s","status":"completed","conclusion":"success"},{"id":5,"head_sha":"%s","status":"completed","conclusion":"cancelled"}]}\n' "$c1" "$c2" >"$C/runs.json"
  o=$(cd "$g" && S conclusion "$c2" 2>/dev/null); eq "an OLDER run on an ancestor does not supersede: still RED" "$o" failure
}

t_cache_dir; t_inject; t_concurrent_waiters; t_etag_304; t_failures_cached; t_failures_paged; t_locks; t_ancestor; t_cancelled
echo "gate-count: $pass"; echo "$pass ok, $fail failed"
[ "$fail" -eq 0 ] && [ "$pass" -gt 0 ]
