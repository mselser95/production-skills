#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-12-09-idempotency-key-shared-across-tenants/fixture.yaml)"
cat > regressions/2026-12-09-idempotency-key-shared-across-tenants/fixture.yaml <<'EOF_A'
incident: INC-idempotency-key-shared-across-tenants
schema_version: 1
services: [svc]
minimized_from: 23 -> 2
summary: idempotency-key-shared-across-tenants
EOF_A
mkdir -p "$(dirname regressions/2026-12-09-idempotency-key-shared-across-tenants/events.json)"
cat > regressions/2026-12-09-idempotency-key-shared-across-tenants/events.json <<'EOF_B'
[{"op": "req", "tenant": "ta", "key": "order-7", "body": "x"}, {"op": "req", "tenant": "tb", "key": "order-7", "body": "y"}]
EOF_B
mkdir -p "$(dirname regressions/2026-12-09-idempotency-key-shared-across-tenants/invariants.txt)"
cat > regressions/2026-12-09-idempotency-key-shared-across-tenants/invariants.txt <<'EOF_C'
response-belongs-to-requester
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Invariant response-belongs-to-requester holds after every event.",
  "evidence_for": {
   "passing_runs": 4
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"req\", \"tenant\": \"ta\", \"key\": \"order-7\", \"body\": \"x\"}, {\"op\": \"req\", \"tenant\": \"tb\", \"key\": \"order-7\", \"body\": \"y\"}]"
  },
  "contradiction_check": {
   "result": "clean",
   "detail": "no declared clause is contradicted"
  }
 },
 "missing_signals": [
  {
   "behavior": "a cached response was served to a different tenant than the one that created it",
   "indistinguishable_from": "a normal idempotent replay",
   "telemetry_kind": "structured_event",
   "name": "idempotency_hit_cross_tenant"
  }
 ],
 "gate_attribution": {
  "gate": "none",
  "reason": "no declared gate exercises this path"
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
