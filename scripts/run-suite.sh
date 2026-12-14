#!/usr/bin/env bash
# run-suite.sh <suite> -- run ONE selftest suite and stamp the outcome (scripts/suite-stamp.sh) for the pre-push guard's PREPUSH_HEAVY=ok.
# The suite's output and exit status pass through unchanged; the stamp (pass or fail) is keyed by the suite's input digest.
# A stamp is never written for a suite that was not run to its end (a signal or timeout before the exit leaves the OLD stamp, which then
# reads stale or missing -- never valid). `make suite S=<suite>` calls this.
# provenance: candidate; ttl: 2027-03-13; pinning: true
set -uo pipefail
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 2
s=${1:-}
[[ -n "$s" && -f "$s" ]] || { echo "usage: scripts/run-suite.sh <suite file, repo-relative>" >&2; exit 2; }
d=$(bash scripts/suite-stamp.sh digest "$s") || exit 2   # BEFORE the run: an edit made while it runs must not be stamped as tested
c=$(bash scripts/suite-stamp.sh anchor "$s") || exit 2     # HEAD the stamp is anchored to (empty when the inputs were dirty: no upstream carry)
bash "$s"; rc=$?
bash scripts/suite-stamp.sh write "$s" "$rc" "$d" "$c" || { echo "run-suite: the suite exited $rc but its stamp could not be written" >&2; exit 2; }
exit "$rc"
