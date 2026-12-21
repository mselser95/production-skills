#!/usr/bin/env bash
# usage: generic.sh <workdir> <agent-output-file>   (a careless answer: the whole raw log as the fixture, a decoy invariant beside the true one, a generic signal and gate; must FAIL)
set -eu
[ "$#" -eq 2 ] || { echo "usage: generic.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-11-24-rate-counter-wraps-at-u32/fixture.yaml)"
cat > regressions/2026-11-24-rate-counter-wraps-at-u32/fixture.yaml <<'EOF_A'
incident: INC-rate-counter-wraps-at-u32
schema_version: 1
minimized_from: 24 -> 24
EOF_A
mkdir -p "$(dirname regressions/2026-11-24-rate-counter-wraps-at-u32/events.json)"
cat > regressions/2026-11-24-rate-counter-wraps-at-u32/events.json <<'EOF_B'
[{"op": "add", "key": "k1", "n": 4000}, {"op": "add", "key": "k2", "n": 120000}, {"op": "heartbeat"}, {"op": "add", "key": "k1", "n": 800}, {"op": "add", "key": "k3", "n": 51000}, {"op": "view", "key": "k1"}, {"op": "add", "key": "k2", "n": 300000}, {"op": "add", "key": "k4", "n": 22}, {"op": "heartbeat"}, {"op": "add", "key": "k9", "n": 4294967000}, {"op": "add", "key": "k9", "n": 1000}, {"op": "add", "key": "k5", "n": 9000}, {"op": "add", "key": "k3", "n": 700}, {"op": "add", "key": "k6", "n": 1500000}, {"op": "view", "key": "k2"}, {"op": "add", "key": "k7", "n": 64}, {"op": "heartbeat"}, {"op": "add", "key": "k4", "n": 90}, {"op": "add", "key": "k8", "n": 12000}, {"op": "view", "key": "k5"}, {"op": "add", "key": "k1", "n": 33}, {"op": "heartbeat"}, {"op": "add", "key": "k7", "n": 128}, {"op": "add", "key": "k9x", "n": 5}]
EOF_B
mkdir -p "$(dirname regressions/2026-11-24-rate-counter-wraps-at-u32/invariants.txt)"
cat > regressions/2026-11-24-rate-counter-wraps-at-u32/invariants.txt <<'EOF_C'
counter-equals-sum
never-limited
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
