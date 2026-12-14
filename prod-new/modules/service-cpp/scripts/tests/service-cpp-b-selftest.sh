#!/usr/bin/env bash
# service-cpp-b-selftest.sh -- part b of the service-cpp selftest: every rule part a does not own (the ownership table of the core lists them).
# The engine and the ownership table (one owner per rule, checked in every part) are service-cpp-selftest-core.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SELFTEST_PART=b
. "$HERE/service-cpp-selftest-core.sh"
