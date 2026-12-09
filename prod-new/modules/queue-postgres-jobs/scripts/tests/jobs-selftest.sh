#!/usr/bin/env bash
# jobs-selftest.sh -- hermetic proof that the queue-postgres-jobs module is intact AND that its check and its properties can fail.
# Thin wrapper over jobs_selftest.py (one python process). Each RED case breaks one guarded thing in a scratch copy of the real module,
# asserts the edit applied, and requires the check to print `FAIL <RULE>:` for the rule that guards it; each MUTANT case breaks the
# pure logic and requires the property tests to go red (its control, the unmutated copy, must be green); each GREEN / NO-OP case makes
# an honest edit and requires `FAIL 0`. Also runs the Python properties, and the Go properties, promtool and shellcheck when they are on PATH.
# Env: SELFTEST_ONLY=<regex> runs only the cases whose name matches and FAILS when it matches none;
#      SELFTEST_COUNT_ONLY=1 prints `would run: N ok, S skipped` from the same case list and the same preconditions, and runs nothing.
# Final line: `N ok, M failed, S skipped` (a skipped case is never counted as ok). Exit 0 none failed, 1 a case failed.
export PYTHONDONTWRITEBYTECODE=1
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec python3 -I -B -u "$here/jobs_selftest.py" "$@"
