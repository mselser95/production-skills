#!/usr/bin/env bash
# lint-parallel-c-selftest.sh -- part c of the lint-parallel suite; the cases, helpers and the part -> case-range map
# are in lint-parallel-selftest.sh (part a). Env, final line and exit status are the suite's. The part is the letter in THIS
# file's name: the main file reads it from $0, which a sourcing wrapper cannot set, so no wrapper names a part by hand.
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lint-parallel-selftest.sh"
