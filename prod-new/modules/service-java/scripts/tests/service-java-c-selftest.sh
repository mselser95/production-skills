#!/usr/bin/env bash
# service-java-c-selftest.sh -- part c of the service-java selftest: every other rule and the cases of no rule (`unscoped`).
# The engine and the ownership table (one owner per rule, checked in every part) are service-java-selftest-core.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SELFTEST_PART=c
. "$HERE/service-java-selftest-core.sh"
