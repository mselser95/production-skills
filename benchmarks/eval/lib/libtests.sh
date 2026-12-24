#!/usr/bin/env bash
# libtests.sh [--shard I/N] [corpus-root] -- run every executable corpus/*/_lib/*-selftest.sh.
# A corpus helper (shared grader code) that ships a selftest has it run by
# `make eval`; a failing one fails the target. Finding none is fine (prints it).
# The selftests are independent (each runs in its own directory, scratch via mktemp), so up to
# LIBTESTS_JOBS (default 4) run at once -- serial, they were 63 s of the 66 s `extras` CI leg.
# Results print in the same sorted order as a serial run, each selftest still run exactly once.
# --shard I/N (CI runs one leg `lib<I>` per shard, Makefile EVAL_LIB_N): the shards together run every selftest EXACTLY once. The split is
# deterministic and balanced by script length (longest first onto the least-loaded shard), so a heavy selftest never shares a runner with
# another heavy one. Each result line carries its wall seconds, so CI shows what a shard spent its time on.
# Exit: 0 all passed (or none) | 1 a selftest failed
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
shard=""
if [[ "${1:-}" == --shard ]]; then
  shard="${2:-}"
  [[ "$shard" =~ ^([0-9]+)/([1-9][0-9]*)$ && ${BASH_REMATCH[1]} -lt ${BASH_REMATCH[2]} ]] || { echo "libtests: --shard wants I/N with 0 <= I < N, got '$shard'" >&2; exit 2; }
  shard_i="${BASH_REMATCH[1]}" shard_n="${BASH_REMATCH[2]}"
  shift 2
fi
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
if [[ -n "$shard" && ${#files[@]} -gt 0 ]]; then
  # longest first (ties by path), each onto the currently least-loaded shard; keep this shard's files in sorted path order
  mine="$(for f in "${files[@]}"; do printf '%s\t%s\n' "$(wc -l <"$f" | tr -d ' ')" "$f"; done \
    | LC_ALL=C sort -t$'\t' -k1,1nr -k2,2 \
    | awk -F'\t' -v n="$shard_n" -v i="$shard_i" '{ b = 0; for (k = 1; k < n; k++) if (load[k] < load[b]) b = k; load[b] += $1 + 1; if (b == i) print $2 }' \
    | LC_ALL=C sort)"
  files=()
  while IFS= read -r f; do [[ -n "$f" ]] && files+=("$f"); done <<<"$mine"
fi
n=${#files[@]} bad=0
pids=() rcs=()
for ((i = 0; i < n; i++)); do
  f="${files[$i]}"
  ( t0=$SECONDS; cd "$(dirname "$f")" && bash "$f"; rc=$?; echo $((SECONDS - t0)) >"$dir/$i.sec"; exit $rc ) >"$dir/$i.log" 2>&1 &
  pids[i]=$!
  # keep at most $jobs in flight: wait for the oldest unreaped one
  if ((i + 1 >= jobs)); then k=$((i + 1 - jobs)); wait "${pids[k]}"; rcs[k]=$?; fi
done
for ((i = 0; i < n; i++)); do
  f="${files[$i]}"
  if [[ -z "${rcs[i]:-}" ]]; then wait "${pids[i]}"; rcs[i]=$?; fi
  if ((rcs[i] == 0)); then
    printf '  ok    %s (%ss)\n' "${f#"$root"/}" "$(cat "$dir/$i.sec" 2>/dev/null || echo '?')"
  else
    printf '  FAIL  %s\n' "${f#"$root"/}"; tail -n 8 "$dir/$i.log"; bad=$((bad + 1))
  fi
done
if (( bad )); then echo "libtests: $bad of $n failed" >&2; exit 1; fi
echo "libtests: ok -- $n corpus helper selftest(s)${shard:+ (shard $shard)}"
