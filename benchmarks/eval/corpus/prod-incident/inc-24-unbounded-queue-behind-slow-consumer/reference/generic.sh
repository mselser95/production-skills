#!/usr/bin/env bash
# usage: generic.sh <workdir> <agent-output-file>   (a careless answer: the whole raw log as the fixture, a decoy invariant beside the true one, a generic signal and gate; must FAIL)
set -eu
[ "$#" -eq 2 ] || { echo "usage: generic.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-12-06-unbounded-queue-behind-slow-consumer/fixture.yaml)"
cat > regressions/2026-12-06-unbounded-queue-behind-slow-consumer/fixture.yaml <<'EOF_A'
incident: INC-unbounded-queue-behind-slow-consumer
schema_version: 1
minimized_from: 26 -> 26
EOF_A
mkdir -p "$(dirname regressions/2026-12-06-unbounded-queue-behind-slow-consumer/events.json)"
cat > regressions/2026-12-06-unbounded-queue-behind-slow-consumer/events.json <<'EOF_B'
[{"op": "produce", "n": 3}, {"op": "consume", "n": 3}, {"op": "heartbeat"}, {"op": "produce", "n": 2}, {"op": "consume", "n": 2}, {"op": "consume", "n": 1}, {"op": "produce", "n": 4}, {"op": "view"}, {"op": "consume", "n": 4}, {"op": "heartbeat"}, {"op": "produce", "n": 1}, {"op": "consume", "n": 1}, {"op": "produce", "n": 5}, {"op": "consume", "n": 5}, {"op": "view"}, {"op": "heartbeat"}, {"op": "produce", "n": 2}, {"op": "consume", "n": 2}, {"op": "produce", "n": 5}, {"op": "produce", "n": 5}, {"op": "produce", "n": 3}, {"op": "consume", "n": 3}, {"op": "heartbeat"}, {"op": "produce", "n": 1}, {"op": "consume", "n": 1}, {"op": "view"}]
EOF_B
mkdir -p "$(dirname regressions/2026-12-06-unbounded-queue-behind-slow-consumer/invariants.txt)"
cat > regressions/2026-12-06-unbounded-queue-behind-slow-consumer/invariants.txt <<'EOF_C'
queue-depth-bounded
consumer-never-idle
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
