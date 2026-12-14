#!/usr/bin/env bash
# service-kotlin-a-selftest.sh -- part a of the service-kotlin selftest: the gradle-shape rule (the in-jdk.sh / audit.sh docker-run shape cases), lock-reach and the small main-purity / ascii / arch-test rules.
# The engine and the ownership table (one owner per rule, checked in every part) are service-kotlin-selftest-core.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SELFTEST_PART=a
. "$HERE/service-kotlin-selftest-core.sh"
