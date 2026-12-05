#!/usr/bin/env bash
# lint-parallel-d-selftest.sh -- part d of the lint-parallel suite; the cases, helpers and the part -> case-range map
# are in lint-parallel-selftest.sh (part a). Env, final line and exit status are the suite's.
LINT_PART="d" exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lint-parallel-selftest.sh" "$@"
