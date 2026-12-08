#!/usr/bin/env bash
# patterns-selftest.sh -- hermetic proof that the cache-patterns module is intact AND that its static check can fail.
# Thin wrapper over patterns_selftest.py (one python process, no per-case fork). Each RED case breaks one guarded thing in a scratch
# copy of the real module, asserts the edit applied, and requires the check to print `FAIL <RULE>:` for the rule that guards it;
# each GREEN case makes an honest edit and requires `FAIL 0`. Also runs the module's vector tests and mutant tests (tests/test_patterns.py).
# Env: SELFTEST_ONLY=<regex> runs only the cases whose name matches and FAILS when it matches none;
#      SELFTEST_COUNT_ONLY=1 prints `would run: N ok, S skipped` from the same case list and the same preconditions, and runs nothing.
# Final line: `N ok, M failed, S skipped` (a skipped case is never counted as ok). Exit 0 none failed, 1 a case failed.
export PYTHONDONTWRITEBYTECODE=1
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec python3 -I -B "$here/patterns_selftest.py" "$@"
