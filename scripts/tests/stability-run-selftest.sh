#!/usr/bin/env bash
# stability-run-selftest.sh -- suite entry for benchmarks/stability-run-selftest.sh (the suite globs only see scripts/tests); runs it whole.
# provenance: candidate; ttl: 2027-03-21; pinning: false
exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/benchmarks/stability-run-selftest.sh" "$@"
