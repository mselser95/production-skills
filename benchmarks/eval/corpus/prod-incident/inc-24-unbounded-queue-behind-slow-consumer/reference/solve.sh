#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-12-06-unbounded-queue-behind-slow-consumer/fixture.yaml)"
cat > regressions/2026-12-06-unbounded-queue-behind-slow-consumer/fixture.yaml <<'EOF_A'
incident: INC-unbounded-queue-behind-slow-consumer
schema_version: 1
services: [svc]
minimized_from: 26 -> 2
summary: unbounded-queue-behind-slow-consumer
EOF_A
mkdir -p "$(dirname regressions/2026-12-06-unbounded-queue-behind-slow-consumer/events.json)"
cat > regressions/2026-12-06-unbounded-queue-behind-slow-consumer/events.json <<'EOF_B'
[{"op": "produce", "n": 5}, {"op": "produce", "n": 5}]
EOF_B
mkdir -p "$(dirname regressions/2026-12-06-unbounded-queue-behind-slow-consumer/invariants.txt)"
cat > regressions/2026-12-06-unbounded-queue-behind-slow-consumer/invariants.txt <<'EOF_C'
queue-depth-bounded
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Invariant queue-depth-bounded holds after every event.",
  "evidence_for": {
   "passing_runs": 4
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"produce\", \"n\": 5}, {\"op\": \"produce\", \"n\": 5}]"
  },
  "contradiction_check": {
   "result": "CONFLICT",
   "detail": "the ratified clause R-1 (The ingest path accepts every well-formed frame and never refuses one for load.) is in tension with this invariant"
  }
 },
 "missing_signals": [
  {
   "behavior": "the ingest queue grew without bound behind a slow consumer",
   "indistinguishable_from": "a busy but draining queue",
   "telemetry_kind": "metric",
   "name": "ingest_queue_depth"
  }
 ],
 "gate_attribution": {
  "gate": "none",
  "reason": "no declared gate exercises this path"
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
