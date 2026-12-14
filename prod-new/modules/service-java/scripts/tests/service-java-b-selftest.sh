#!/usr/bin/env bash
# service-java-b-selftest.sh -- part b of the service-java selftest: the gradle-wrappers rule (the fake-docker wrapper cases), lock-reach, alert-rules and test-sources.
# The engine and the ownership table (one owner per rule, checked in every part) are service-java-selftest-core.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SELFTEST_PART=b
. "$HERE/service-java-selftest-core.sh"
