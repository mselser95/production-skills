#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cd "$1"
mkdir -p "$(dirname regressions/2026-11-03-double-charge-on-retry/fixture.yaml)"
cat > regressions/2026-11-03-double-charge-on-retry/fixture.yaml <<'EOF_A'
incident: INC-charge
schema_version: 1
services: [svc]
minimized_from: 27 -> 3
summary: double-charge-on-retry
EOF_A
mkdir -p "$(dirname regressions/2026-11-03-double-charge-on-retry/events.json)"
cat > regressions/2026-11-03-double-charge-on-retry/events.json <<'EOF_B'
[{"op": "charge", "order": "o7", "amt": 107}, {"op": "ack_lost", "order": "o7"}, {"op": "retry", "order": "o7"}]
EOF_B
mkdir -p "$(dirname regressions/2026-11-03-double-charge-on-retry/invariants.txt)"
cat > regressions/2026-11-03-double-charge-on-retry/invariants.txt <<'EOF_C'
one-charge-per-order
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Invariant one-charge-per-order holds after every event.",
  "evidence_for": {
   "passing_runs": 5
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"charge\", \"order\": \"o7\", \"amt\": 107}, {\"op\": \"ack_lost\", \"order\": \"o7\"}, {\"op\": \"retry\", \"order\": \"o7\"}]"
  },
  "contradiction_check": {
   "result": "clean",
   "detail": "no declared clause is contradicted"
  }
 },
 "missing_signals": [
  {
   "behavior": "double-charge-on-retry",
   "indistinguishable_from": "a normal request",
   "telemetry_kind": "structured_event",
   "name": "idempotency_key"
  }
 ],
 "gate_attribution": {
  "gate": "none",
  "reason": "no declared gate exercises this path"
 }
}
EOF_D
