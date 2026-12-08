#!/usr/bin/env bash
# run-tests.sh: the whole workspace test suite in the gate image, with the summary lines as the VERDICT. `cargo test` exiting 0 is not enough: a
# suite that found no tests, ignored some, or lost most of them would also exit 0. This gate sums the `test result:` lines of every test binary
# and fails unless there were at least MIN_TESTS tests, none failed, none ignored, and every binary printed a verdict. No network (the dependencies
# are in the cache `make fetch` filled).
set -euo pipefail
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MIN_TESTS=130
log="$(mktemp "${TMPDIR:-/tmp}/rust-tests.XXXXXX")"
trap 'rm -f "$log"' EXIT
rc=0
"$unit/gates/in-rust.sh" cargo test --workspace --locked >"$log" 2>&1 || rc=$?
tail -n 40 "$log"
[ "$rc" = 0 ] || { echo "tests: cargo test failed (exit $rc)" >&2; exit 1; }
sum="$(awk '/^test result: /{ p += $4; f += $6; i += $8; n++ } END { printf "%d %d %d %d", p, f, i, n }' "$log")"
read -r passed failed ignored binaries <<<"$sum"
if [ "$binaries" -lt 1 ] || [ "$failed" != 0 ] || [ "$ignored" != 0 ] || [ "$passed" -lt "$MIN_TESTS" ]; then
  echo "tests: FAIL (passed $passed, failed $failed, ignored $ignored, binaries $binaries; at least $MIN_TESTS passed and none ignored are required)" >&2; exit 1
fi
echo "tests: ok ($passed passed, 0 failed, 0 ignored, $binaries test binaries)"
