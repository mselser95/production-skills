#!/usr/bin/env bash
# prepush-blind-property2-selftest.sh -- second half (odd areas) of the p538 old-subset-of-new property; the logic lives in prepush-blind-property-selftest.sh (PART=2).
# provenance: candidate; ttl: 2027-03-21; pinning: true
# Exit: 0 all cases ok - 1 a case failed - 2 cannot run.
PART=2
export PART
MUTANT_SET=2   # picks the second set of mutants of the core (its selftest-edit part)
export MUTANT_SET
# the core carries the countable summary line; sourcing it (not exec) is what prepush-summary.sh lint recognises as a thin driver
# shellcheck source=prepush-blind-property-selftest.sh
source "$(dirname "${BASH_SOURCE[0]}")/prepush-blind-property-selftest.sh"
