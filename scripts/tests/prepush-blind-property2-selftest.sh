#!/usr/bin/env bash
# prepush-blind-property2-selftest.sh -- second half (odd areas) of the p538 old-subset-of-new property; the logic lives in prepush-blind-property-selftest.sh (PART=2).
# provenance: candidate; ttl: 2027-03-21; pinning: true
# Exit: 0 all cases ok - 1 a case failed - 2 cannot run.
PART=2 exec bash "$(dirname "${BASH_SOURCE[0]}")/prepush-blind-property-selftest.sh" "$@"
