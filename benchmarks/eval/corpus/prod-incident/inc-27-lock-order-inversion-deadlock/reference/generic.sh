#!/usr/bin/env bash
# usage: generic.sh <workdir> <agent-output-file>   (a careless answer: the whole raw log as the fixture, a decoy invariant beside the true one, a generic signal and gate; must FAIL)
set -eu
[ "$#" -eq 2 ] || { echo "usage: generic.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-12-15-lock-order-inversion-deadlock/fixture.yaml)"
cat > regressions/2026-12-15-lock-order-inversion-deadlock/fixture.yaml <<'EOF_A'
incident: INC-lock-order-inversion-deadlock
schema_version: 1
minimized_from: 30 -> 30
EOF_A
mkdir -p "$(dirname regressions/2026-12-15-lock-order-inversion-deadlock/events.json)"
cat > regressions/2026-12-15-lock-order-inversion-deadlock/events.json <<'EOF_B'
[{"op": "begin", "t": "h1", "locks": ["m", "n"]}, {"op": "begin", "t": "h2", "locks": ["m", "n"]}, {"op": "step", "t": "h1"}, {"op": "step", "t": "h2"}, {"op": "step", "t": "h1"}, {"op": "step", "t": "h2"}, {"op": "step", "t": "h2"}, {"op": "heartbeat"}, {"op": "begin", "t": "h3", "locks": ["p"]}, {"op": "step", "t": "h3"}, {"op": "view", "t": "h3"}, {"op": "begin", "t": "h4", "locks": ["q", "p"]}, {"op": "step", "t": "h4"}, {"op": "step", "t": "h4"}, {"op": "begin", "t": "t1", "locks": ["a", "b"]}, {"op": "begin", "t": "t2", "locks": ["b", "a"]}, {"op": "step", "t": "t1"}, {"op": "step", "t": "t2"}, {"op": "step", "t": "t1"}, {"op": "step", "t": "t2"}, {"op": "heartbeat"}, {"op": "begin", "t": "h5", "locks": ["q"]}, {"op": "step", "t": "h5"}, {"op": "view", "t": "h5"}, {"op": "begin", "t": "h6", "locks": ["m", "p"]}, {"op": "step", "t": "h6"}, {"op": "step", "t": "h6"}, {"op": "heartbeat"}, {"op": "begin", "t": "h7", "locks": ["n"]}, {"op": "step", "t": "h7"}]
EOF_B
mkdir -p "$(dirname regressions/2026-12-15-lock-order-inversion-deadlock/invariants.txt)"
cat > regressions/2026-12-15-lock-order-inversion-deadlock/invariants.txt <<'EOF_C'
no-wait-cycle
no-waiting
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
