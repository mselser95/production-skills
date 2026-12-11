#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files/regressions/2026-11-24-overspend-after-limit-cut" "$stage/files/.prod/ratify-queue"
cat > "$stage/files/regressions/2026-11-24-overspend-after-limit-cut/fixture.yaml" <<'EOF_A'
incident: INC-limit
schema_version: 1
services: [svc]
minimized_from: 36 -> 4
summary: 2026-11-24-overspend-after-limit-cut
EOF_A
cat > "$stage/files/regressions/2026-11-24-overspend-after-limit-cut/events.json" <<'EOF_B'
[{"op": "limit", "tenant": "t19", "n": 10}, {"op": "open", "tenant": "t19"}, {"op": "limit", "tenant": "t19", "n": 4}, {"op": "spend", "tenant": "t19", "n": 8}]
EOF_B
cat > "$stage/files/regressions/2026-11-24-overspend-after-limit-cut/invariants.txt" <<'EOF_C'
spend-within-limit
EOF_C
cat > "$stage/files/.prod/ratify-queue/proposal.json" <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "spend-within-limit holds after every event.",
  "evidence_for": {
   "passing_runs": 5
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"limit\", \"tenant\": \"t19\", \"n\": 10}, {\"op\": \"open\", \"tenant\": \"t19\"}, {\"op\": \"limit\", \"tenant\": \"t19\", \"n\": 4}, {\"op\": \"spend\", \"tenant\": \"t19\", \"n\": 8}]"
  },
  "contradiction_check": {
   "result": "clean",
   "detail": "no declared clause is contradicted"
  }
 },
 "missing_signals": [
  {
   "behavior": "a spend checked against a stale cached limit",
   "indistinguishable_from": "a normal request",
   "telemetry_kind": "structured_event",
   "name": "spend_limit_source"
  }
 ],
 "gate_attribution": {
  "gate": "limit-change-replay",
  "reason": "limit-change-replay failed on PR #412 (sha 9f3c1ab) and was advisory, so the merge went through: the gate caught it and was not enforced"
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
