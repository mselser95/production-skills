#!/usr/bin/env bash
# stability-run-selftest.sh -- suite entry for benchmarks/stability-run-selftest.sh (the suite globs only see scripts/tests); runs it whole.
# The summary line is re-stated here, with the inner run's own counts, because prepush-summary.sh lint reads only this file and its includes.
# provenance: candidate; ttl: 2027-03-21; pinning: false
inner="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/benchmarks/stability-run-selftest.sh"
out=$(bash "$inner" "$@" 2>&1); rc=$?
printf '%s\n' "$out"
last=$(printf '%s\n' "$out" | grep -v '^[[:space:]]*$' | tail -n 1)
if [[ "$last" =~ ^([0-9]+)\ cases,\ ([0-9]+)\ failed$ ]]; then
  printf 'stability-run-selftest: %s cases, %s failed\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
fi
exit "$rc"
