#!/usr/bin/env bash
# service-kotlin-d-selftest.sh -- part d of the service-kotlin selftest: the in-jdk.sh / audit.sh wrapper harness (the gradle-shape.2 unit of the ownership table of the core).
# The engine and the ownership table (one owner per rule, checked in every part) are service-kotlin-selftest-core.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SELFTEST_PART=d
. "$HERE/service-kotlin-selftest-core.sh"
