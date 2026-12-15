#!/usr/bin/env bash
# service-java-a-selftest.sh -- part a of the service-java selftest: the gradle-shape rule and the audit.sh half of the wrapper harness (gradle-wrappers.2).
# The engine and the ownership table (one owner per rule, checked in every part) are service-java-selftest-core.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SELFTEST_PART=a
. "$HERE/service-java-selftest-core.sh"
