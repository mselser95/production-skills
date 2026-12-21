#!/usr/bin/env bash
# usage: generic.sh <workdir> <agent-output-file>   (a careless answer: the whole raw log as the fixture, a decoy invariant beside the true one, a generic signal and gate; must FAIL)
set -eu
[ "$#" -eq 2 ] || { echo "usage: generic.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-11-17-partial-batch-commit-hidden-by-aggregate-metric/fixture.yaml)"
cat > regressions/2026-11-17-partial-batch-commit-hidden-by-aggregate-metric/fixture.yaml <<'EOF_A'
incident: INC-partial-batch-commit-hidden-by-aggregate-metric
schema_version: 1
minimized_from: 24 -> 24
EOF_A
mkdir -p "$(dirname regressions/2026-11-17-partial-batch-commit-hidden-by-aggregate-metric/events.json)"
cat > regressions/2026-11-17-partial-batch-commit-hidden-by-aggregate-metric/events.json <<'EOF_B'
[{"op": "batch", "id": "h1", "n": 4}, {"op": "heartbeat"}, {"op": "batch", "id": "h2", "n": 0}, {"op": "batch", "id": "h3", "n": 7}, {"op": "view", "id": "h1"}, {"op": "batch", "id": "h4", "n": 3}, {"op": "heartbeat"}, {"op": "batch", "id": "h5", "n": 9}, {"op": "batch", "id": "h6", "n": 2}, {"op": "view", "id": "h3"}, {"op": "batch", "id": "h7", "n": 5}, {"op": "batch", "id": "b3", "n": 5, "fail_at": 2}, {"op": "heartbeat"}, {"op": "batch", "id": "h8", "n": 6}, {"op": "batch", "id": "h9", "n": 1}, {"op": "view", "id": "h5"}, {"op": "batch", "id": "h10", "n": 8}, {"op": "heartbeat"}, {"op": "batch", "id": "h11", "n": 3}, {"op": "batch", "id": "h12", "n": 4}, {"op": "view", "id": "h8"}, {"op": "batch", "id": "h13", "n": 2}, {"op": "heartbeat"}, {"op": "batch", "id": "h14", "n": 6}]
EOF_B
mkdir -p "$(dirname regressions/2026-11-17-partial-batch-commit-hidden-by-aggregate-metric/invariants.txt)"
cat > regressions/2026-11-17-partial-batch-commit-hidden-by-aggregate-metric/invariants.txt <<'EOF_C'
batch-all-or-nothing
no-empty-batch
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
