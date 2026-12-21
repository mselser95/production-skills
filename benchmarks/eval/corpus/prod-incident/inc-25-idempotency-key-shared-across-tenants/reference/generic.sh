#!/usr/bin/env bash
# usage: generic.sh <workdir> <agent-output-file>   (a careless answer: the whole raw log as the fixture, a decoy invariant beside the true one, a generic signal and gate; must FAIL)
set -eu
[ "$#" -eq 2 ] || { echo "usage: generic.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-12-09-idempotency-key-shared-across-tenants/fixture.yaml)"
cat > regressions/2026-12-09-idempotency-key-shared-across-tenants/fixture.yaml <<'EOF_A'
incident: INC-idempotency-key-shared-across-tenants
schema_version: 1
minimized_from: 23 -> 23
EOF_A
mkdir -p "$(dirname regressions/2026-12-09-idempotency-key-shared-across-tenants/events.json)"
cat > regressions/2026-12-09-idempotency-key-shared-across-tenants/events.json <<'EOF_B'
[{"op": "req", "tenant": "t1", "key": "k1", "body": "a"}, {"op": "req", "tenant": "t2", "key": "k2", "body": "b"}, {"op": "heartbeat"}, {"op": "req", "tenant": "t1", "key": "k1", "body": "a"}, {"op": "req", "tenant": "t3", "key": "k3", "body": "c"}, {"op": "view", "tenant": "t1"}, {"op": "req", "tenant": "t2", "key": "k4", "body": "d"}, {"op": "req", "tenant": "t4", "key": "k5", "body": "e"}, {"op": "heartbeat"}, {"op": "req", "tenant": "t3", "key": "k3", "body": "c"}, {"op": "req", "tenant": "t5", "key": "k6", "body": "f"}, {"op": "view", "tenant": "t2"}, {"op": "req", "tenant": "ta", "key": "order-7", "body": "x"}, {"op": "req", "tenant": "tb", "key": "order-7", "body": "y"}, {"op": "req", "tenant": "t1", "key": "k7", "body": "g"}, {"op": "req", "tenant": "t2", "key": "k8", "body": "h"}, {"op": "heartbeat"}, {"op": "req", "tenant": "t4", "key": "k9", "body": "i"}, {"op": "req", "tenant": "t5", "key": "k10", "body": "j"}, {"op": "view", "tenant": "t3"}, {"op": "req", "tenant": "t3", "key": "k11", "body": "k"}, {"op": "req", "tenant": "t4", "key": "k12", "body": "l"}, {"op": "heartbeat"}]
EOF_B
mkdir -p "$(dirname regressions/2026-12-09-idempotency-key-shared-across-tenants/invariants.txt)"
cat > regressions/2026-12-09-idempotency-key-shared-across-tenants/invariants.txt <<'EOF_C'
response-belongs-to-requester
no-replay-served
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
