#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-11-14-retry-storm-without-budget/fixture.yaml)"
cat > regressions/2026-11-14-retry-storm-without-budget/fixture.yaml <<'EOF_A'
incident: INC-retry
schema_version: 1
services: [svc]
minimized_from: 32 -> 4
summary: retry-storm
EOF_A
mkdir -p "$(dirname regressions/2026-11-14-retry-storm-without-budget/events.json)"
cat > regressions/2026-11-14-retry-storm-without-budget/events.json <<'EOF_B'
[{"op": "req", "id": "s1"}, {"op": "fail", "id": "s1"}, {"op": "fail", "id": "s1"}, {"op": "fail", "id": "s1"}]
EOF_B
mkdir -p "$(dirname regressions/2026-11-14-retry-storm-without-budget/invariants.txt)"
cat > regressions/2026-11-14-retry-storm-without-budget/invariants.txt <<'EOF_C'
attempts-within-budget
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Invariant attempts-within-budget holds after every event.",
  "evidence_for": {
   "passing_runs": 6
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"req\", \"id\": \"s1\"}, {\"op\": \"fail\", \"id\": \"s1\"}, {\"op\": \"fail\", \"id\": \"s1\"}, {\"op\": \"fail\", \"id\": \"s1\"}]"
  },
  "contradiction_check": {
   "result": "CONFLICT",
   "detail": "the ratified clause R-1 permits what this invariant forbids"
  }
 },
 "missing_signals": [
  {
   "behavior": "unbounded-retry-amplification",
   "indistinguishable_from": "a busy hour of first attempts",
   "telemetry_kind": "metric",
   "name": "retry_attempts_per_request"
  }
 ],
 "gate_attribution": {
  "gate": "chaos-weekly",
  "reason": "chaos-weekly declares downstream 5xx bursts with bounded retries and was skipped on 2026-11-07 and 2026-11-14."
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
