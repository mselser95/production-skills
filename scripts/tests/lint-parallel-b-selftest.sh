#!/usr/bin/env bash
# lint-parallel-b-selftest.sh -- part b of the lint-parallel suite; the cases, helpers and the part -> case-range map
# are in lint-parallel-selftest.sh (part a). Env, final line and exit status are the suite's.
LINT_PART="b" exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lint-parallel-selftest.sh" "$@"
