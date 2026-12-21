#!/usr/bin/env bash
# land-lock-refresh-only-selftest.sh -- `land-lock.sh --refresh-only` (the landing train's last step) in a fixture clone with a stub
# guard, a stub run-suite and a git SHIM that records every git call. Cases: (1) a stale suite is refreshed on the current tip and the
# run exits 0; (2) it takes no lock and writes no land-lock log line; (3) it never merges or fetches (HEAD stays although origin
# moved) and ignores a RED master; (4) a failing suite exits 8 and the output names it and its FAIL line; (5) NO `git push` is ever
# invoked (shim log), also when a suite fails; (6) nothing stale -> exit 0, no suite run. MUTATIONS of a copy, each must go RED:
# (7) the refresh-only exit removed (it falls through to the lock); (8) the merge skip removed; (9) the failing-suite rc swallowed;
# (10) a push added to the refresh-only branch (the shim sees it). LAND_LOCK=<file> swaps the subject.
# Why: ADR-0005's train merged 46 rows "all gates green" and land-lock --refresh then stopped the push 5 times on defects the train
# never ran; the train now runs this same preflight once at the final tip.
# provenance: candidate; ttl: 2027-03-21; pinning: true
# Exit: 0 all cases ok - 1 a case failed - 2 cannot run.
set -uo pipefail
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset PREPUSH_RED_MASTER LAND_LOCK_PREFLIGHT
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
subject="${LAND_LOCK:-$root/scripts/land-lock.sh}"
[[ -f "$subject" ]] || { echo "FAIL: missing $subject" >&2; exit 2; }
T="$(mktemp -d "${TMPDIR:-/tmp}/ll-refresh-only.XXXXXX")" || exit 2
trap 'rm -rf "$T"' EXIT
CASES=0; FAILED=0
check() { CASES=$((CASES + 1)); if [[ "$2" == "$3" ]]; then printf '  ok   %-70s %s\n' "$1" "$3"; else printf '  FAIL %-70s expected=%s actual=%s\n' "$1" "$2" "$3" >&2; FAILED=$((FAILED + 1)); fi; }

REALGIT="$(command -v git)"
mkdir -p "$T/shim"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$GITSHIM_LOG"\nexec "%s" "$@"\n' "$REALGIT" > "$T/shim/git"; chmod +x "$T/shim/git"
# stub guard: --red-only is RED (exit 1); --list-stale lists every needs-<s> file in the cwd without a stamp
cat > "$T/guard.sh" <<'G'
#!/usr/bin/env bash
case "${1:-}" in
  --red-only) exit 1 ;;
  --list-stale) for f in needs-*; do [[ -e "$f" ]] || continue; s="${f#needs-}"; [[ -e "$STUB_STAMPS/$s" ]] || printf 'stale\t%s\n' "$s"; done; exit 0 ;;
esac
exit 0
G
# stub run-suite: records the run, a fail-<s> file in the cwd makes it fail with a FAIL line
cat > "$T/runsuite.sh" <<'R'
#!/usr/bin/env bash
echo "$1" >> "$STUB_RUNS"
if [[ -e "fail-$1" ]]; then echo "FAIL case 3 of $1: planted"; exit 1; fi
touch "$STUB_STAMPS/$1"
R

fx() { # fx <suites...>: origin + wt clone with needs-<s> files; origin then gets one more commit. prints the fixture dir
  local n d s; n=$(ls -d "$T"/fx* 2>/dev/null | wc -l | tr -d ' '); d="$T/fx$n"; mkdir -p "$d/stamps"
  "$REALGIT" init -q --bare -b master "$d/origin.git"; "$REALGIT" clone -q "$d/origin.git" "$d/wt" 2>/dev/null
  for s in "$@"; do : > "$d/wt/needs-$s"; done; : > "$d/wt/base"
  "$REALGIT" -C "$d/wt" add -A; "$REALGIT" -C "$d/wt" commit -q -m base; "$REALGIT" -C "$d/wt" push -q origin HEAD:master 2>/dev/null
  "$REALGIT" -C "$d/wt" branch -q -u origin/master 2>/dev/null
  "$REALGIT" clone -q "$d/origin.git" "$d/other" 2>/dev/null; : > "$d/other/moved"; "$REALGIT" -C "$d/other" add -A
  "$REALGIT" -C "$d/other" commit -q -m moved; "$REALGIT" -C "$d/other" push -q origin HEAD:master 2>/dev/null
  echo "$d"
}
run_ro() { # run_ro <dir> <subject> [args]: prints "rc"; output in <dir>/out
  local d="$1" sub="$2"; shift 2
  : > "$d/runs"; : > "$d/gitlog"
  ( cd "$d/wt" && PATH="$T/shim:$PATH" GITSHIM_LOG="$d/gitlog" STUB_STAMPS="$d/stamps" STUB_RUNS="$d/runs" LAND_LOCK_DIR="$d/ll" \
      LAND_LOCK_GUARD="$T/guard.sh" LAND_LOCK_RUN_SUITE="$T/runsuite.sh" LAND_LOCK_REMOTE="origin master" \
      timeout 60 bash "$sub" --refresh-only "$@" > "$d/out" 2>&1; echo $? )
}
head_of() { "$REALGIT" -C "$1/wt" rev-parse HEAD; }

# 1-3, 5: stale suites refreshed on the current tip; no lock, no log, no merge/fetch, no push; a red master is ignored
d=$(fx a b); h0=$(head_of "$d"); rc=$(run_ro "$d" "$subject")
check "1 --refresh-only: exit 0" 0 "$rc"
check "1 both stale suites ran" "a|b" "$(sort "$d/runs" | paste -sd'|' -)"
check "2 no lock file and no land-lock log line" "none" "$([[ -e "$d/ll/land.lock" || -e "$d/ll/land-lock.log" ]] && echo present || echo none)"
check "3 HEAD unchanged (no merge) although origin moved" "$h0" "$(head_of "$d")"
check "3 no fetch/merge git call; the red master did not refuse" "0" "$(grep -cE '^(fetch|merge|pull)' "$d/gitlog")"
check "5 no git push invoked (shim log)" "0" "$(grep -cE '(^| )push( |$)' "$d/gitlog")"

# 4: a failing suite
d=$(fx a b); : > "$d/wt/fail-b"; rc=$(run_ro "$d" "$subject")
check "4 failing suite: exit 8" 8 "$rc"
check "4 output names the suite and its FAIL line" "2" "$(grep -cE 'refresh of b failed|FAIL case 3 of b: planted' "$d/out")"
check "5 no git push invoked when a suite fails" "0" "$(grep -cE '(^| )push( |$)' "$d/gitlog")"

# 6: nothing stale
d=$(fx); rc=$(run_ro "$d" "$subject")
check "6 nothing stale: exit 0, no suite run" "0 0" "$rc $(wc -l < "$d/runs" | tr -d ' ')"

mutate() { # mutate <name> <sed expr>: a copy of the subject, prints its path; empty when the sed changed nothing
  cp "$subject" "$T/mut-$1.sh"; sed -i.bak "$2" "$T/mut-$1.sh"; rm -f "$T/mut-$1.sh.bak"
  cmp -s "$subject" "$T/mut-$1.sh" && { echo ""; return; }; echo "$T/mut-$1.sh"
}
# 7: the refresh-only exit removed -> falls through to the lock (lock log written) -> case 2 RED
m=$(mutate exit 's/^if (( refresh_only )); then preflight_checks; exit \$?; fi.*$/:/')
if [[ -z "$m" ]]; then check "7 mutation changed the subject" changed same; else
  d=$(fx a); LAND_LOCK_MAX_HOLD_S=5 run_ro "$d" "$m" > /dev/null
  check "7 MUTATION no refresh-only exit: the lock is taken (RED)" present "$([[ -e "$d/ll/land-lock.log" || -e "$d/ll/land.lock" ]] && echo present || echo none)"; fi
# 8: the merge skip removed -> the merge runs and HEAD moves -> case 3 RED
m=$(mutate merge 's/if (( refresh_only )); then pre_tip=/if false; then pre_tip=/')
if [[ -z "$m" ]]; then check "8 mutation changed the subject" changed same; else
  d=$(fx a); h0=$(head_of "$d"); run_ro "$d" "$m" > /dev/null
  check "8 MUTATION merge not skipped: HEAD moves (RED)" moved "$([[ "$(head_of "$d")" == "$h0" ]] && echo same || echo moved)"; fi
# 9: the failing-suite rc swallowed -> exit 0 -> case 4 RED
m=$(mutate rc 's/refresh of \$s failed" >&2; return 8;/refresh of $s failed" >\&2; :;/')
if [[ -z "$m" ]]; then check "9 mutation changed the subject" changed same; else
  d=$(fx a b); : > "$d/wt/fail-b"; rc=$(run_ro "$d" "$m")
  check "9 MUTATION failing suite swallowed: exit is not 8 (RED)" notfail "$([[ "$rc" == 8 ]] && echo 8 || echo notfail)"; fi
# 10: a push added to the refresh-only branch -> the shim sees it -> case 5 RED
m=$(mutate push 's/^if (( refresh_only )); then preflight_checks;/if (( refresh_only )); then git push origin HEAD:refs\/heads\/x; preflight_checks;/')
if [[ -z "$m" ]]; then check "10 mutation changed the subject" changed same; else
  d=$(fx a); run_ro "$d" "$m" > /dev/null
  check "10 MUTATION push added: the shim records it (RED)" 1 "$(grep -cE '(^| )push( |$)' "$d/gitlog")"; fi

printf '%s cases, %s failed\n' "$CASES" "$FAILED"
[[ $FAILED -eq 0 ]]
