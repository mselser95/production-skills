#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-12-02-outbox-relay-reorders-after-rebalance/fixture.yaml)"
cat > regressions/2026-12-02-outbox-relay-reorders-after-rebalance/fixture.yaml <<'EOF_A'
incident: INC-outbox-relay-reorders-after-rebalance
schema_version: 1
services: [svc]
minimized_from: 28 -> 6
summary: outbox-relay-reorders-after-rebalance
EOF_A
mkdir -p "$(dirname regressions/2026-12-02-outbox-relay-reorders-after-rebalance/events.json)"
cat > regressions/2026-12-02-outbox-relay-reorders-after-rebalance/events.json <<'EOF_B'
[{"op": "enqueue", "agg": "a1", "seq": 1}, {"op": "enqueue", "agg": "a1", "seq": 2}, {"op": "poll", "w": "w1"}, {"op": "rebalance"}, {"op": "relay", "w": "w2"}, {"op": "relay", "w": "w2"}]
EOF_B
mkdir -p "$(dirname regressions/2026-12-02-outbox-relay-reorders-after-rebalance/invariants.txt)"
cat > regressions/2026-12-02-outbox-relay-reorders-after-rebalance/invariants.txt <<'EOF_C'
per-aggregate-order
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Invariant per-aggregate-order holds after every event.",
  "evidence_for": {
   "passing_runs": 4
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"enqueue\", \"agg\": \"a1\", \"seq\": 1}, {\"op\": \"enqueue\", \"agg\": \"a1\", \"seq\": 2}, {\"op\": \"poll\", \"w\": \"w1\"}, {\"op\": \"rebalance\"}, {\"op\": \"relay\", \"w\": \"w2\"}, {\"op\": \"relay\", \"w\": \"w2\"}]"
  },
  "contradiction_check": {
   "result": "clean",
   "detail": "no declared clause is contradicted"
  }
 },
 "missing_signals": [
  {
   "behavior": "an aggregate's events were delivered out of sequence after a rebalance",
   "indistinguishable_from": "an in-order delivery",
   "telemetry_kind": "structured_event",
   "name": "relay_delivered_seq_regression"
  }
 ],
 "gate_attribution": {
  "gate": "rebalance-chaos",
  "reason": "gate rebalance-chaos is the one that exercises this path"
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
