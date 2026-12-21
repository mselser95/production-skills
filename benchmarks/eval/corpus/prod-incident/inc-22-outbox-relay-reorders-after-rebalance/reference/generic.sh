#!/usr/bin/env bash
# usage: generic.sh <workdir> <agent-output-file>   (a careless answer: the whole raw log as the fixture, a decoy invariant beside the true one, a generic signal and gate; must FAIL)
set -eu
[ "$#" -eq 2 ] || { echo "usage: generic.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-12-02-outbox-relay-reorders-after-rebalance/fixture.yaml)"
cat > regressions/2026-12-02-outbox-relay-reorders-after-rebalance/fixture.yaml <<'EOF_A'
incident: INC-outbox-relay-reorders-after-rebalance
schema_version: 1
minimized_from: 28 -> 28
EOF_A
mkdir -p "$(dirname regressions/2026-12-02-outbox-relay-reorders-after-rebalance/events.json)"
cat > regressions/2026-12-02-outbox-relay-reorders-after-rebalance/events.json <<'EOF_B'
[{"op": "enqueue", "agg": "a5", "seq": 1}, {"op": "relay", "w": "w1"}, {"op": "heartbeat"}, {"op": "enqueue", "agg": "a5", "seq": 2}, {"op": "enqueue", "agg": "a6", "seq": 1}, {"op": "relay", "w": "w1"}, {"op": "relay", "w": "w2"}, {"op": "view", "agg": "a5"}, {"op": "enqueue", "agg": "a5", "seq": 3}, {"op": "poll", "w": "w1"}, {"op": "rebalance"}, {"op": "relay", "w": "w2"}, {"op": "heartbeat"}, {"op": "enqueue", "agg": "a6", "seq": 2}, {"op": "relay", "w": "w2"}, {"op": "enqueue", "agg": "a1", "seq": 1}, {"op": "enqueue", "agg": "a1", "seq": 2}, {"op": "poll", "w": "w1"}, {"op": "rebalance"}, {"op": "relay", "w": "w2"}, {"op": "relay", "w": "w2"}, {"op": "enqueue", "agg": "a7", "seq": 1}, {"op": "relay", "w": "w1"}, {"op": "view", "agg": "a6"}, {"op": "enqueue", "agg": "a7", "seq": 2}, {"op": "relay", "w": "w2"}, {"op": "heartbeat"}, {"op": "relay", "w": "w1"}]
EOF_B
mkdir -p "$(dirname regressions/2026-12-02-outbox-relay-reorders-after-rebalance/invariants.txt)"
cat > regressions/2026-12-02-outbox-relay-reorders-after-rebalance/invariants.txt <<'EOF_C'
per-aggregate-order
no-rebalance-requeue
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
