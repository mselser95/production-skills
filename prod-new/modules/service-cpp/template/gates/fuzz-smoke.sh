#!/usr/bin/env bash
# fuzz-smoke.sh SECONDS: run INSIDE the Clang image over build/fuzz (cmake --preset fuzz). Runs each libFuzzer target for a
# bounded time from its checked-in seed corpus (fuzz/corpus/<kind>), writing new inputs to a scratch directory, never to
# the tree. A crash, a sanitizer report, a failed invariant (abort) or a run that executes no input is red.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
secs="${1:-10}"
[[ $secs =~ ^[1-9][0-9]{0,2}$ ]] || { echo "fuzz-smoke: SECONDS must be 1..999" >&2; exit 2; }
for kind in http journal; do
  [ -n "$(find "fuzz/corpus/$kind" -type f | head -n 1)" ] || { echo "fuzz-smoke: fuzz/corpus/$kind holds no seed" >&2; exit 1; }
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/fuzz-smoke.XXXXXX")"
  log="$scratch/log"
  mkdir "$scratch/new"
  rc=0
  "build/fuzz/fuzz_$kind" "$scratch/new" "fuzz/corpus/$kind" -max_total_time="$secs" -max_len=9000 -artifact_prefix="$scratch/" -print_final_stats=1 >"$log" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ] || grep -Eq 'ERROR: |SUMMARY: |libFuzzer: (deadly|fuzz target exited|timeout)' "$log"; then
    tail -n 30 "$log" >&2; echo "fuzz-smoke: $kind failed (exit $rc)" >&2; exit 1
  fi
  runs="$(sed -n 's/^stat::number_of_executed_units: //p' "$log")"
  [[ $runs =~ ^[0-9]+$ ]] && [ "$runs" -ge 100 ] || { echo "fuzz-smoke: $kind executed '$runs' inputs: the run did not happen" >&2; exit 1; }
  echo "fuzz-smoke: $kind ok ($runs inputs in ${secs}s)"
  rm -rf "$scratch"
done
