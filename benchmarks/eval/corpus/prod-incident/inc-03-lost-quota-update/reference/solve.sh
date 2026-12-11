#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-11-03-lost-quota-update/fixture.yaml)"
cat > regressions/2026-11-03-lost-quota-update/fixture.yaml <<'EOF_A'
incident: INC-quota
schema_version: 1
services: [svc]
minimized_from: 32 -> 4
summary: lost-quota-update
EOF_A
mkdir -p "$(dirname regressions/2026-11-03-lost-quota-update/events.json)"
cat > regressions/2026-11-03-lost-quota-update/events.json <<'EOF_B'
[{"op": "read", "w": "wa", "t": "t9"}, {"op": "read", "w": "wb", "t": "t9"}, {"op": "write", "w": "wa", "t": "t9", "n": 4}, {"op": "write", "w": "wb", "t": "t9", "n": 6}]
EOF_B
mkdir -p "$(dirname regressions/2026-11-03-lost-quota-update/invariants.txt)"
cat > regressions/2026-11-03-lost-quota-update/invariants.txt <<'EOF_C'
usage-equals-grants
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Invariant usage-equals-grants holds after every event.",
  "evidence_for": {
   "passing_runs": 5
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"read\", \"w\": \"wa\", \"t\": \"t9\"}, {\"op\": \"read\", \"w\": \"wb\", \"t\": \"t9\"}, {\"op\": \"write\", \"w\": \"wa\", \"t\": \"t9\", \"n\": 4}, {\"op\": \"write\", \"w\": \"wb\", \"t\": \"t9\", \"n\": 6}]"
  },
  "contradiction_check": {
   "result": "clean",
   "detail": "no declared clause is contradicted"
  }
 },
 "missing_signals": [
  {
   "behavior": "lost-quota-update",
   "indistinguishable_from": "a normal request",
   "telemetry_kind": "structured_event",
   "name": "usage_version"
  }
 ],
 "gate_attribution": {
  "gate": "none",
  "reason": "no declared gate exercises this path"
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
