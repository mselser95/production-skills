#!/usr/bin/env bash
# run-tests.sh BINARY: runs a test binary and judges it by the runner's OWN summary line, read once the runner exited 0:
# `tests: N run, 0 failed, 0 skipped` with N >= 1. A run of zero tests, a failure or a skipped test is red. Used inside
# the toolchain image for the plain, the sanitizer and the GCC runs, so every run is judged the same way.
set -uo pipefail
bin="${1:?usage: run-tests.sh BINARY}"
out="$(mktemp "${TMPDIR:-/tmp}/run-tests.out.XXXXXX")"; err="$(mktemp "${TMPDIR:-/tmp}/run-tests.err.XXXXXX")"
"$bin" >"$out" 2>"$err"; rc=$?
cat "$out"
if [ "$rc" -ne 0 ]; then cat "$err" >&2; rm -f "$out" "$err"; echo "run-tests: $bin exited $rc" >&2; exit 1; fi
if ! grep -Eq '^tests: [1-9][0-9]* run, 0 failed, 0 skipped$' "$out"; then
  cat "$err" >&2; rm -f "$out" "$err"; echo "run-tests: the summary is not 'N run, 0 failed, 0 skipped' with N >= 1" >&2; exit 1
fi
rm -f "$out" "$err"
