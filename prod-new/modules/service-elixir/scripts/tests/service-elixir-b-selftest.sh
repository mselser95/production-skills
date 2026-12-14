#!/usr/bin/env bash
# service-elixir-b-selftest.sh -- part b of the service-elixir selftest (the rules the #own table of service-elixir-selftest-core.sh gives part b).
# The engine and the ownership table (one owner per rule, checked in every part) are service-elixir-selftest-core.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SELFTEST_PART=b
. "$HERE/service-elixir-selftest-core.sh"
