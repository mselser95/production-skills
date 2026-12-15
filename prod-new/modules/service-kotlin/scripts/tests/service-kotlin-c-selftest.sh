#!/usr/bin/env bash
# service-kotlin-c-selftest.sh -- part c of the service-kotlin selftest: alert-rules, test-sources, lock-reach and the purity / pin / suppression / report / shipped rules (the ownership table of the core lists them).
# The engine and the ownership table (one owner per rule, checked in every part) are service-kotlin-selftest-core.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SELFTEST_PART=c
. "$HERE/service-kotlin-selftest-core.sh"
