#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cd "$1"
mkdir -p "$(dirname regressions/2026-11-03-duplicate-webhook-effect/fixture.yaml)"
cat > regressions/2026-11-03-duplicate-webhook-effect/fixture.yaml <<'EOF_A'
incident: INC-webhook
schema_version: 1
services: [svc]
minimized_from: 17 -> 2
summary: duplicate-webhook-effect
EOF_A
mkdir -p "$(dirname regressions/2026-11-03-duplicate-webhook-effect/events.json)"
cat > regressions/2026-11-03-duplicate-webhook-effect/events.json <<'EOF_B'
[{"op": "deliver", "id": "e9"}, {"op": "redeliver", "id": "e9"}]
EOF_B
mkdir -p "$(dirname regressions/2026-11-03-duplicate-webhook-effect/invariants.txt)"
cat > regressions/2026-11-03-duplicate-webhook-effect/invariants.txt <<'EOF_C'
effect-at-most-once
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Invariant effect-at-most-once holds after every event.",
  "evidence_for": {
   "passing_runs": 5
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"deliver\", \"id\": \"e9\"}, {\"op\": \"redeliver\", \"id\": \"e9\"}]"
  },
  "contradiction_check": {
   "result": "clean",
   "detail": "no declared clause is contradicted"
  }
 },
 "missing_signals": [
  {
   "behavior": "duplicate-webhook-effect",
   "indistinguishable_from": "a normal request",
   "telemetry_kind": "structured_event",
   "name": "delivery_id"
  }
 ],
 "gate_attribution": {
  "gate": "none",
  "reason": "no declared gate exercises this path"
 }
}
EOF_D
