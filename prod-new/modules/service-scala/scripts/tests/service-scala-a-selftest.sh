#!/usr/bin/env bash
# service-scala-a-selftest.sh -- part a of the service-scala selftest (the ownership table of the core lists its rules).
# The engine and the ownership table (one owner per rule, checked in every part) are service-scala-selftest-core.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SELFTEST_PART=a
. "$HERE/service-scala-selftest-core.sh"
