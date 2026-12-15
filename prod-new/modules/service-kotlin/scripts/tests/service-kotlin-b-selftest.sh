#!/usr/bin/env bash
# service-kotlin-b-selftest.sh -- part b of the service-kotlin selftest: every rule the parts a, c and d do not own (the ownership table of the core lists them).
# The engine and the ownership table (one owner per rule, checked in every part) are service-kotlin-selftest-core.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SELFTEST_PART=b
. "$HERE/service-kotlin-selftest-core.sh"
