#!/usr/bin/env bash
# libtests.sh [corpus-root] -- run every executable corpus/*/_lib/*-selftest.sh.
# A corpus helper (shared grader code) that ships a selftest has it run by
# `make eval`; a failing one fails the target. Finding none is fine (prints it).
# The selftests are independent (each runs in its own directory, scratch via mktemp), so up to
# LIBTESTS_JOBS (default 4) run at once -- serial, they were 63 s of the 66 s `extras` CI leg.
# Results print in the same sorted order as a serial run, each selftest still run exactly once.
# Exit: 0 all passed (or none) | 1 a selftest failed
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
root="${1:-$here/corpus}"
jobs="${LIBTESTS_JOBS:-4}"
case "$jobs" in '' | *[!0-9]* | 0) jobs=1 ;; esac
dir="$(mktemp -d "${TMPDIR:-/tmp}/eval-libtest.XXXXXX")"
trap 'rm -rf "$dir"' EXIT
files=()
for f in "$root"/*/_lib/*-selftest.sh; do
  [[ -f "$f" && -x "$f" ]] || continue
  files+=("$f")
done
n=${#files[@]} bad=0
pids=() rcs=()
for ((i = 0; i < n; i++)); do
  f="${files[$i]}"
  ( cd "$(dirname "$f")" && bash "$f" ) >"$dir/$i.log" 2>&1 &
  pids[i]=$!
  # keep at most $jobs in flight: wait for the oldest unreaped one
  if ((i + 1 >= jobs)); then k=$((i + 1 - jobs)); wait "${pids[k]}"; rcs[k]=$?; fi
done
for ((i = 0; i < n; i++)); do
  f="${files[$i]}"
  if [[ -z "${rcs[i]:-}" ]]; then wait "${pids[i]}"; rcs[i]=$?; fi
  if ((rcs[i] == 0)); then
    printf '  ok    %s\n' "${f#"$root"/}"
  else
    printf '  FAIL  %s\n' "${f#"$root"/}"; tail -n 8 "$dir/$i.log"; bad=$((bad + 1))
  fi
done
if (( bad )); then echo "libtests: $bad of $n failed" >&2; exit 1; fi
echo "libtests: ok -- $n corpus helper selftest(s)"
