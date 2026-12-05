#!/usr/bin/env bash
# lint-parallel-c-selftest.sh -- part c of the lint-parallel suite; the cases, helpers and the part -> case-range map
# are in lint-parallel-selftest.sh (part a). Env, final line and exit status are the suite's.
LINT_PART="c" exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lint-parallel-selftest.sh" "$@"
