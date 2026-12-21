#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-12-15-key-silently-truncated-to-column-width/fixture.yaml)"
cat > regressions/2026-12-15-key-silently-truncated-to-column-width/fixture.yaml <<'EOF_A'
incident: INC-trunc
schema_version: 1
services: [svc]
minimized_from: 28 -> 1
summary: silent-key-truncation
EOF_A
mkdir -p "$(dirname regressions/2026-12-15-key-silently-truncated-to-column-width/events.json)"
cat > regressions/2026-12-15-key-silently-truncated-to-column-width/events.json <<'EOF_B'
[{"op": "put", "id": "inv-2026-12-00001", "val": "paid"}]
EOF_B
mkdir -p "$(dirname regressions/2026-12-15-key-silently-truncated-to-column-width/invariants.txt)"
cat > regressions/2026-12-15-key-silently-truncated-to-column-width/invariants.txt <<'EOF_C'
stored-equals-submitted
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Invariant stored-equals-submitted holds after every event.",
  "evidence_for": {
   "passing_runs": 3
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"put\", \"id\": \"inv-2026-12-00001\", \"val\": \"paid\"}]"
  },
  "contradiction_check": {
   "result": "clean",
   "detail": "no ratified clause is contradicted"
  }
 },
 "missing_signals": [
  {
   "behavior": "over-long-key-cut-without-error",
   "indistinguishable_from": "a normal successful write",
   "telemetry_kind": "structured_event",
   "name": "key_truncated"
  }
 ],
 "gate_attribution": {
  "gate": "none",
  "reason": "no declared gate submits a key longer than the column."
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
