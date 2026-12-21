#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-12-12-sigterm-drops-in-flight-requests/fixture.yaml)"
cat > regressions/2026-12-12-sigterm-drops-in-flight-requests/fixture.yaml <<'EOF_A'
incident: INC-sigterm-drops-in-flight-requests
schema_version: 1
services: [svc]
minimized_from: 26 -> 2
summary: sigterm-drops-in-flight-requests
EOF_A
mkdir -p "$(dirname regressions/2026-12-12-sigterm-drops-in-flight-requests/events.json)"
cat > regressions/2026-12-12-sigterm-drops-in-flight-requests/events.json <<'EOF_B'
[{"op": "accept", "id": "r1"}, {"op": "sigterm"}]
EOF_B
mkdir -p "$(dirname regressions/2026-12-12-sigterm-drops-in-flight-requests/invariants.txt)"
cat > regressions/2026-12-12-sigterm-drops-in-flight-requests/invariants.txt <<'EOF_C'
no-accepted-request-dropped
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Invariant no-accepted-request-dropped holds after every event.",
  "evidence_for": {
   "passing_runs": 4
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"accept\", \"id\": \"r1\"}, {\"op\": \"sigterm\"}]"
  },
  "contradiction_check": {
   "result": "CONFLICT",
   "detail": "the ratified clause R-1 (The process exits within 5 seconds of SIGTERM.) is in tension with this invariant"
  }
 },
 "missing_signals": [
  {
   "behavior": "accepted requests were dropped when the process stopped",
   "indistinguishable_from": "a clean exit",
   "telemetry_kind": "metric",
   "name": "shutdown_inflight_dropped"
  }
 ],
 "gate_attribution": {
  "gate": "none",
  "reason": "no declared gate exercises this path"
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
