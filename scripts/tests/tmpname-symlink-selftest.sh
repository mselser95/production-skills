#!/usr/bin/env bash
# provenance: derived -- guards the unpredictable temp names in scripts/ci-status.sh (failures cache) and scripts/lint-parallel.sh (cache_store).
# tmpname-symlink-selftest.sh -- a symlink planted at the OLD predictable temp name is never followed.
#
# Both scripts used to write through `>`/`>>` to a name an attacker could predict ($out.tmp.$$ ; $cdir/.e.$$.$i). They now take
# `mktemp "<same dir>/.<name>.XXXXXX"` and `mv -f` it into place. Each case plants a symlink (to a file OUTSIDE the cache dir) at
# the old name for every ancestor pid of the running fake tool, runs the writing path, and requires the outside file unchanged,
# the planting to have happened (else the case proves nothing), no temp file left behind, and the normal output byte-identical
# to what the old code printed.
#
# Usage: tmpname-symlink-selftest.sh [--mutations]
#   --mutations  restore the predictable name in a scratch COPY of each subject, one at a time; the suite must go RED.
# Env:   CI_STATUS_SUBJECT, LINT_PARALLEL_SUBJECT  scripts under test.
# Output: one line per check, then "N ok, M failed". Exit 0 all ok, 1 any failure.
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false   # race-classes GITMAINT: no detached `git maintenance` after a fixture commit while the case copies or removes the repo
set -uo pipefail
case ${BASH_SOURCE[0]} in */*) here=$(cd "${BASH_SOURCE[0]%/*}" && pwd) ;; *) here=$(pwd) ;; esac
cis=${CI_STATUS_SUBJECT:-$here/../ci-status.sh}
lps=${LINT_PARALLEL_SUBJECT:-$here/../lint-parallel.sh}
SELF="$here/${BASH_SOURCE[0]##*/}"
[ -r "$cis" ] && [ -r "$lps" ] || { echo "no subject" >&2; exit 2; }

if [ "${1:-}" = --mutations ]; then
  W=$(mktemp -d "${TMPDIR:-/tmp}/tmpname-mut.XXXXXX"); trap 'rm -rf "$W"' EXIT
  green=0; red=0
  for m in cistatus lintparallel; do
    cp "$cis" "$W/ci.sh"; cp "$lps" "$W/lp.sh"
    # shellcheck disable=SC2016  # the sed program is literal text
    case $m in
      cistatus) sed '/^    tmp=\$(mktemp "\$CACHE\/\.failures-/s/^.*$/    tmp="$out.tmp.$$"; : >"$tmp"/' "$cis" >"$W/ci.sh" ;;
      lintparallel) sed '/tmp=\$(mktemp "\$cdir\/\.e\.XXXXXX"/s/tmp=\$(mktemp[^|]*||[^;]*;\{0,1\}.*$/tmp=$cdir\/.e.$$.$i/' "$lps" >"$W/lp.sh" ;;
    esac
    case $m in cistatus) cmp -s "$cis" "$W/ci.sh" && { echo "UNAPPLIED $m"; green=$((green + 1)); continue; } ;; *) cmp -s "$lps" "$W/lp.sh" && { echo "UNAPPLIED $m"; green=$((green + 1)); continue; } ;; esac
    out=$(CI_STATUS_SUBJECT="$W/ci.sh" LINT_PARALLEL_SUBJECT="$W/lp.sh" bash "$SELF" 2>&1); rc=$?
    if [ "$rc" -ne 0 ]; then red=$((red + 1)); echo "RED   $m: $(printf '%s\n' "$out" | grep -m1 '^FAIL')"
    else green=$((green + 1)); echo "GREEN $m (the suite did not notice)"; fi
  done
  echo "$red RED, $green not RED"
  [ "$green" -eq 0 ]; exit $?
fi

T=$(mktemp -d "${TMPDIR:-/tmp}/tmpname-st.XXXXXX"); trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "ok:   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL: $1"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }
OUTSIDE=$T/outside; ORIG_PATH=$PATH
mkdir -p "$T/bin"

# ---- ci-status: a fake gh that plants the old name for every ancestor pid on every call
cat >"$T/bin/gh" <<'GH'
#!/usr/bin/env bash
F=${FAKE:?}; path=""
[ "$1" = api ] || exit 9; shift
while [ $# -gt 0 ]; do case $1 in --include|-H) [ "$1" = -H ] && shift ;; *) path=$1 ;; esac; shift; done
p=$PPID
while [ "${p:-0}" -gt 1 ]; do
  ln -sf "$OUTSIDE" "$CI_STATUS_CACHE_DIR/failures-77.txt.tmp.$p" && echo planted >>"$F/planted"
  p=$(ps -o ppid= -p "$p" | tr -d ' ')
done
hdr() { printf 'HTTP/2.0 200 OK\r\netag: "v"\r\nx-ratelimit-remaining: 4000\r\n\r\n'; }
case $path in
  repos/o/r/actions/workflows/*/runs*) hdr; echo '{"workflow_runs":[{"id":77,"head_sha":"aaaaaaaa","status":"completed","conclusion":"failure"}]}' ;;
  repos/o/r/actions/runs/77/jobs*) hdr; echo '{"jobs":[{"id":901,"name":"unit","conclusion":"failure"},{"id":902,"name":"lint","conclusion":"success"}]}' ;;
  repos/o/r/actions/jobs/901/logs) hdr; printf '2026-12-12T00:00:01Z ok  pkg/a\n2026-12-12T00:00:02Z --- FAIL: TestBoom (0.01s)\n2026-12-12T00:00:03Z FAIL\n' ;;
  *) printf 'HTTP/2.0 404 Not Found\r\n\r\n' ;;
esac
GH
chmod +x "$T/bin/gh"

t_ci() {
  local W=$T/ci; rm -rf "$W"; mkdir -p "$W/fake"; echo orig >"$OUTSIDE"
  local out rc
  out=$(FAKE=$W/fake OUTSIDE=$OUTSIDE CI_STATUS_CACHE_DIR=$W/cache CI_STATUS_REPO=o/r CI_STATUS_TTL=60 PATH="$T/bin:$ORIG_PATH" bash "$cis" failures aaaaaaaa 2>/dev/null); rc=$?
  eq "ci-status: failures still exits 1 on a failed run" "$rc" 1
  if [ -s "$W/fake/planted" ]; then ok "ci-status: the old predictable name was planted (the case is not vacuous)"; else bad "ci-status: nothing was planted"; fi
  eq "ci-status: the file behind the planted symlink is unchanged" "$(cat "$OUTSIDE")" orig
  local want='run 77 concluded failure
== job unit (901)
2026-12-12T00:00:02Z --- FAIL: TestBoom (0.01s)
2026-12-12T00:00:03Z FAIL'
  eq "ci-status: the normal output is what the old code printed" "$out" "$want"
  eq "ci-status: the cached failures file holds the same text" "$(cat "$W/cache/failures-77.txt")" "$(printf '%s' "$want" | tail -n +2)"
  if [ -L "$W/cache/failures-77.txt" ]; then bad "ci-status: the cache file is a symlink"; else ok "ci-status: the cache file is a regular file"; fi
  eq "ci-status: no temp file is left behind" "$(find "$W/cache" -maxdepth 1 -name '.failures-*' | wc -l | tr -d ' ')" 0
}

# ---- lint-parallel: a fake shellcheck that plants the old name for every ancestor pid
cat >"$T/bin/shellcheck" <<'SC'
#!/bin/bash
case "$*" in *--version*) echo "ShellCheck - shell script analysis tool"; echo "version: 0.0-fake"; exit 0 ;; esac
p=$PPID
while [ "${p:-0}" -gt 1 ]; do
  ln -sf "$OUTSIDE" "$CACHE_D/.e.$p.1" && echo planted >>"$PLANTED"
  p=$(ps -o ppid= -p "$p" | tr -d ' ')
done
echo "warn in $*"; exit 1
SC
chmod +x "$T/bin/shellcheck"

t_lint() {
  local W=$T/lp; rm -rf "$W"; mkdir -p "$W/repo" "$W/cache" "$W/tmp"; echo orig >"$OUTSIDE"
  ( cd "$W/repo" && git init -q . && printf 'echo a\n' >a.sh && git add -A && git -c user.email=a@b -c user.name=n commit -qm i ) >/dev/null 2>&1 || { bad "lint-parallel: git fixture"; return; }
  local run1 rc run2 rc2 ent
  run1=$(cd "$W/repo" && TMPDIR=$W/tmp OUTSIDE=$OUTSIDE CACHE_D=$W/cache PLANTED=$W/planted PATH="$T/bin:$ORIG_PATH" LINT_CACHE=on LINT_CACHE_DIR=$W/cache LINT_JOBS=1 bash "$lps" 2>&1); rc=$?
  eq "lint-parallel: findings still exit 1" "$rc" 1
  if [ -s "$W/planted" ]; then ok "lint-parallel: the old predictable name was planted (the case is not vacuous)"; else bad "lint-parallel: nothing was planted"; fi
  eq "lint-parallel: the file behind the planted symlink is unchanged" "$(cat "$OUTSIDE")" orig
  eq "lint-parallel: the normal output is what the old code printed" "$run1" "lint: cache on: 0 hit(s), 1 run
warn in -x -S warning -- a.sh
shellcheck: 1 real file(s) linted for 1 tracked path(s); 0 symlink(s) resolve to a file already linted; severity=warning
shellcheck: findings in 1 of 1 real file(s)"
  ent=$(find "$W/cache" -maxdepth 1 -type f -name '*-a.sh' | head -1)
  if [ -n "$ent" ] && [ ! -L "$ent" ]; then ok "lint-parallel: the cache entry is a regular file"; else bad "lint-parallel: no regular cache entry"; fi
  eq "lint-parallel: the entry body is the tool's own output" "$(tail -n +9 -- "${ent:-/dev/null}")" "warn in -x -S warning -- a.sh"
  eq "lint-parallel: the entry header is the cache format" "$(head -1 -- "${ent:-/dev/null}")" lint-cache-v1
  run2=$(cd "$W/repo" && TMPDIR=$W/tmp OUTSIDE=$OUTSIDE CACHE_D=$W/cache PLANTED=$W/planted PATH="$T/bin:$ORIG_PATH" LINT_CACHE=on LINT_CACHE_DIR=$W/cache LINT_JOBS=1 bash "$lps" 2>&1); rc2=$?
  eq "lint-parallel: the entry is served on a second run (1 hit, same findings)" "$rc2:$(printf '%s\n' "$run2" | head -1)" "1:lint: cache on: 1 hit(s), 0 run"
  eq "lint-parallel: no .e.XXXXXX temp file is left behind" "$(find "$W/cache" -maxdepth 1 -name '.e.*' ! -type l | wc -l | tr -d ' ')" 0
}

t_ci; t_lint
echo "$pass ok, $fail failed"
echo "gate-count: $pass"
[ "$fail" -eq 0 ]
