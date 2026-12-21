#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-12-07-poison-message-blocks-partition/fixture.yaml)"
cat > regressions/2026-12-07-poison-message-blocks-partition/fixture.yaml <<'EOF_A'
incident: INC-poison
schema_version: 1
services: [svc]
minimized_from: 29 -> 5
summary: poison-message
EOF_A
mkdir -p "$(dirname regressions/2026-12-07-poison-message-blocks-partition/events.json)"
cat > regressions/2026-12-07-poison-message-blocks-partition/events.json <<'EOF_B'
[{"op": "enqueue", "id": "bad", "fail_times": 99}, {"op": "poll"}, {"op": "poll"}, {"op": "poll"}, {"op": "poll"}]
EOF_B
mkdir -p "$(dirname regressions/2026-12-07-poison-message-blocks-partition/invariants.txt)"
cat > regressions/2026-12-07-poison-message-blocks-partition/invariants.txt <<'EOF_C'
no-head-of-line-block
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Invariant no-head-of-line-block holds after every event.",
  "evidence_for": {
   "passing_runs": 4
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"enqueue\", \"id\": \"bad\", \"fail_times\": 99}, {\"op\": \"poll\"}, {\"op\": \"poll\"}, {\"op\": \"poll\"}, {\"op\": \"poll\"}]"
  },
  "contradiction_check": {
   "result": "clean",
   "detail": "no ratified clause is contradicted"
  }
 },
 "missing_signals": [
  {
   "behavior": "one-message-redelivered-forever",
   "indistinguishable_from": "a slow consumer",
   "telemetry_kind": "metric",
   "name": "message_redelivery_count"
  }
 ],
 "gate_attribution": {
  "gate": "none",
  "reason": "no declared gate feeds the consumer a message it cannot parse."
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
