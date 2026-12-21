#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-12-09-pool-exhausted-by-leaked-connection/fixture.yaml)"
cat > regressions/2026-12-09-pool-exhausted-by-leaked-connection/fixture.yaml <<'EOF_A'
incident: INC-pool
schema_version: 1
services: [svc]
minimized_from: 30 -> 2
summary: pool-exhausted-by-leaked-connection
EOF_A
mkdir -p "$(dirname regressions/2026-12-09-pool-exhausted-by-leaked-connection/events.json)"
cat > regressions/2026-12-09-pool-exhausted-by-leaked-connection/events.json <<'EOF_B'
[{"op": "begin", "id": "r1"}, {"op": "error", "id": "r1"}]
EOF_B
mkdir -p "$(dirname regressions/2026-12-09-pool-exhausted-by-leaked-connection/invariants.txt)"
cat > regressions/2026-12-09-pool-exhausted-by-leaked-connection/invariants.txt <<'EOF_C'
no-leaked-connections
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Invariant no-leaked-connections holds after every event.",
  "evidence_for": {
   "passing_runs": 5
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"begin\", \"id\": \"r1\"}, {\"op\": \"error\", \"id\": \"r1\"}]"
  },
  "contradiction_check": {
   "result": "clean",
   "detail": "no ratified clause is contradicted"
  }
 },
 "missing_signals": [
  {
   "behavior": "connection-held-after-request-failed",
   "indistinguishable_from": "a busy pool",
   "telemetry_kind": "metric",
   "name": "db_pool_connections_in_use"
  }
 ],
 "gate_attribution": {
  "gate": "none",
  "reason": "no declared gate checks the pool after a failing request."
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
