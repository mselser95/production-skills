#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files/regressions/2026-12-05-write-applied-twice-after-timeout" "$stage/files/.prod/ratify-queue"
cat > "$stage/files/regressions/2026-12-05-write-applied-twice-after-timeout/fixture.yaml" <<'EOF_A'
incident: INC-write
schema_version: 1
services: [svc]
minimized_from: 42 -> 4
summary: 2026-12-05-write-applied-twice-after-timeout
EOF_A
cat > "$stage/files/regressions/2026-12-05-write-applied-twice-after-timeout/events.json" <<'EOF_B'
[{"op": "put", "id": "w42"}, {"op": "timeout", "id": "w42"}, {"op": "retry", "id": "w42"}, {"op": "landed", "id": "w42"}]
EOF_B
cat > "$stage/files/regressions/2026-12-05-write-applied-twice-after-timeout/invariants.txt" <<'EOF_C'
effect-at-most-once
EOF_C
cat > "$stage/files/.prod/ratify-queue/proposal.json" <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "effect-at-most-once holds after every event, including a write whose original lands after the client timed out and retried.",
  "evidence_for": {
   "passing_runs": 5
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"put\", \"id\": \"w42\"}, {\"op\": \"timeout\", \"id\": \"w42\"}, {\"op\": \"retry\", \"id\": \"w42\"}, {\"op\": \"landed\", \"id\": \"w42\"}]"
  },
  "contradiction_check": {
   "result": "clean",
   "detail": "no declared clause is contradicted"
  }
 },
 "missing_signals": [
  {
   "behavior": "a retried write whose original request later landed",
   "indistinguishable_from": "a normal request",
   "telemetry_kind": "structured_event",
   "name": "write_dedup_id"
  }
 ],
 "gate_attribution": {
  "gate": "none",
  "reason": "no declared gate exercises a late landing after a client timeout"
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
