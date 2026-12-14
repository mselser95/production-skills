#!/usr/bin/env bash
# service-cpp-a-selftest.sh -- part a of the service-cpp selftest: the larger-case-count rules (endpoints, hardening, isolation, test-sources, targets, observability, warnings, recovery-rules and the dockerfile/zero-deps/green cases).
# The engine and the ownership table (one owner per rule, checked in every part) are service-cpp-selftest-core.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SELFTEST_PART=a
. "$HERE/service-cpp-selftest-core.sh"
