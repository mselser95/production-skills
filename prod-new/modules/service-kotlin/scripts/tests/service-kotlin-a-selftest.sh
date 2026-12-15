#!/usr/bin/env bash
# service-kotlin-a-selftest.sh -- part a of the service-kotlin selftest: the gradle-shape rule (the check-fast / build.gradle.kts / in-jdk.sh text mutations) and the small ascii / arch-test / files / native-mode / secrets / usage / harness rules.
# The engine and the ownership table (one owner per rule, checked in every part) are service-kotlin-selftest-core.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SELFTEST_PART=a
. "$HERE/service-kotlin-selftest-core.sh"
