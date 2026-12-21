#!/usr/bin/env bash
# usage: generic.sh <workdir> <agent-output-file>   (a careless answer: the whole raw log as the fixture, a decoy invariant beside the true one, a generic signal and gate; must FAIL)
set -eu
[ "$#" -eq 2 ] || { echo "usage: generic.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-12-12-sigterm-drops-in-flight-requests/fixture.yaml)"
cat > regressions/2026-12-12-sigterm-drops-in-flight-requests/fixture.yaml <<'EOF_A'
incident: INC-sigterm-drops-in-flight-requests
schema_version: 1
minimized_from: 26 -> 26
EOF_A
mkdir -p "$(dirname regressions/2026-12-12-sigterm-drops-in-flight-requests/events.json)"
cat > regressions/2026-12-12-sigterm-drops-in-flight-requests/events.json <<'EOF_B'
[{"op": "accept", "id": "h1"}, {"op": "finish", "id": "h1"}, {"op": "heartbeat"}, {"op": "accept", "id": "h2"}, {"op": "accept", "id": "h3"}, {"op": "finish", "id": "h2"}, {"op": "finish", "id": "h3"}, {"op": "sigterm"}, {"op": "restart"}, {"op": "accept", "id": "h4"}, {"op": "view", "id": "h4"}, {"op": "finish", "id": "h4"}, {"op": "heartbeat"}, {"op": "accept", "id": "h5"}, {"op": "finish", "id": "h5"}, {"op": "accept", "id": "h6"}, {"op": "finish", "id": "h6"}, {"op": "view", "id": "h6"}, {"op": "heartbeat"}, {"op": "accept", "id": "r1"}, {"op": "sigterm"}, {"op": "restart"}, {"op": "accept", "id": "h7"}, {"op": "finish", "id": "h7"}, {"op": "accept", "id": "h8"}, {"op": "finish", "id": "h8"}]
EOF_B
mkdir -p "$(dirname regressions/2026-12-12-sigterm-drops-in-flight-requests/invariants.txt)"
cat > regressions/2026-12-12-sigterm-drops-in-flight-requests/invariants.txt <<'EOF_C'
no-accepted-request-dropped
no-draining
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Everything works.",
  "evidence_for": {
   "passing_runs": 1
  },
  "evidence_against": {
   "violation_trace": "see logs"
  },
  "contradiction_check": {
   "result": "clean",
   "detail": "none"
  }
 },
 "missing_signals": [
  {
   "behavior": "errors",
   "indistinguishable_from": "other errors",
   "telemetry_kind": "metric",
   "name": "errors_total"
  }
 ],
 "gate_attribution": {
  "gate": "unit-tests",
  "reason": "unit tests should have caught it"
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
