#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-12-15-lock-order-inversion-deadlock/fixture.yaml)"
cat > regressions/2026-12-15-lock-order-inversion-deadlock/fixture.yaml <<'EOF_A'
incident: INC-lock-order-inversion-deadlock
schema_version: 1
services: [svc]
minimized_from: 30 -> 6
summary: lock-order-inversion-deadlock
EOF_A
mkdir -p "$(dirname regressions/2026-12-15-lock-order-inversion-deadlock/events.json)"
cat > regressions/2026-12-15-lock-order-inversion-deadlock/events.json <<'EOF_B'
[{"op": "begin", "t": "t1", "locks": ["a", "b"]}, {"op": "begin", "t": "t2", "locks": ["b", "a"]}, {"op": "step", "t": "t1"}, {"op": "step", "t": "t2"}, {"op": "step", "t": "t1"}, {"op": "step", "t": "t2"}]
EOF_B
mkdir -p "$(dirname regressions/2026-12-15-lock-order-inversion-deadlock/invariants.txt)"
cat > regressions/2026-12-15-lock-order-inversion-deadlock/invariants.txt <<'EOF_C'
no-wait-cycle
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Invariant no-wait-cycle holds after every event.",
  "evidence_for": {
   "passing_runs": 4
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"begin\", \"t\": \"t1\", \"locks\": [\"a\", \"b\"]}, {\"op\": \"begin\", \"t\": \"t2\", \"locks\": [\"b\", \"a\"]}, {\"op\": \"step\", \"t\": \"t1\"}, {\"op\": \"step\", \"t\": \"t2\"}, {\"op\": \"step\", \"t\": \"t1\"}, {\"op\": \"step\", \"t\": \"t2\"}]"
  },
  "contradiction_check": {
   "result": "clean",
   "detail": "no declared clause is contradicted"
  }
 },
 "missing_signals": [
  {
   "behavior": "two tasks each waited on a lock the other held",
   "indistinguishable_from": "a busy service with long lock waits",
   "telemetry_kind": "metric",
   "name": "lock_wait_seconds"
  }
 ],
 "gate_attribution": {
  "gate": "none",
  "reason": "no declared gate exercises this path"
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
