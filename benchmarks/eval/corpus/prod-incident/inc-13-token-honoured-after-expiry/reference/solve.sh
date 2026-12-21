#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-11-21-token-honoured-after-expiry/fixture.yaml)"
cat > regressions/2026-11-21-token-honoured-after-expiry/fixture.yaml <<'EOF_A'
incident: INC-skew
schema_version: 1
services: [svc]
minimized_from: 35 -> 4
summary: token-honoured-after-expiry
EOF_A
mkdir -p "$(dirname regressions/2026-11-21-token-honoured-after-expiry/events.json)"
cat > regressions/2026-11-21-token-honoured-after-expiry/events.json <<'EOF_B'
[{"op": "issue", "tok": "x2", "ttl": 30}, {"op": "advance", "dt": 40}, {"op": "skew", "node": "c", "by": -45}, {"op": "use", "tok": "x2", "node": "c"}]
EOF_B
mkdir -p "$(dirname regressions/2026-11-21-token-honoured-after-expiry/invariants.txt)"
cat > regressions/2026-11-21-token-honoured-after-expiry/invariants.txt <<'EOF_C'
no-use-after-expiry
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Invariant no-use-after-expiry holds after every event.",
  "evidence_for": {
   "passing_runs": 4
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"issue\", \"tok\": \"x2\", \"ttl\": 30}, {\"op\": \"advance\", \"dt\": 40}, {\"op\": \"skew\", \"node\": \"c\", \"by\": -45}, {\"op\": \"use\", \"tok\": \"x2\", \"node\": \"c\"}]"
  },
  "contradiction_check": {
   "result": "clean",
   "detail": "no ratified clause is contradicted"
  }
 },
 "missing_signals": [
  {
   "behavior": "node-clock-behind-issuer",
   "indistinguishable_from": "a token used inside its lifetime",
   "telemetry_kind": "metric",
   "name": "node_clock_offset_seconds"
  }
 ],
 "gate_attribution": {
  "gate": "none",
  "reason": "no declared gate runs a node with a skewed clock."
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
