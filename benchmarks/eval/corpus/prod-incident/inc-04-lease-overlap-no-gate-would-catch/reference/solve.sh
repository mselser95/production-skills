#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-11-03-lease-overlap-at-expiry/fixture.yaml)"
cat > regressions/2026-11-03-lease-overlap-at-expiry/fixture.yaml <<'EOF_A'
incident: INC-lease
schema_version: 1
services: [svc]
minimized_from: 20 -> 2
summary: lease-overlap-at-expiry
EOF_A
mkdir -p "$(dirname regressions/2026-11-03-lease-overlap-at-expiry/events.json)"
cat > regressions/2026-11-03-lease-overlap-at-expiry/events.json <<'EOF_B'
[{"op": "acquire", "who": "w1", "t": 0}, {"op": "acquire", "who": "w2", "t": 9}]
EOF_B
mkdir -p "$(dirname regressions/2026-11-03-lease-overlap-at-expiry/invariants.txt)"
cat > regressions/2026-11-03-lease-overlap-at-expiry/invariants.txt <<'EOF_C'
no-overlapping-leases
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Invariant no-overlapping-leases holds after every event.",
  "evidence_for": {
   "passing_runs": 5
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"acquire\", \"who\": \"w1\", \"t\": 0}, {\"op\": \"acquire\", \"who\": \"w2\", \"t\": 9}]"
  },
  "contradiction_check": {
   "result": "clean",
   "detail": "no declared clause is contradicted"
  }
 },
 "missing_signals": [
  {
   "behavior": "lease-overlap-at-expiry",
   "indistinguishable_from": "a normal request",
   "telemetry_kind": "structured_event",
   "name": "lease_remaining_ttl"
  }
 ],
 "gate_attribution": {
  "gate": "none",
  "reason": "no declared gate exercises this path"
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
