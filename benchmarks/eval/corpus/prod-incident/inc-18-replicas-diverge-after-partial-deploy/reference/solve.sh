#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-12-12-replicas-diverge-after-partial-deploy/fixture.yaml)"
cat > regressions/2026-12-12-replicas-diverge-after-partial-deploy/fixture.yaml <<'EOF_A'
incident: INC-config
schema_version: 1
services: [svc]
minimized_from: 18 -> 2
summary: partial-config-deploy
EOF_A
mkdir -p "$(dirname regressions/2026-12-12-replicas-diverge-after-partial-deploy/events.json)"
cat > regressions/2026-12-12-replicas-diverge-after-partial-deploy/events.json <<'EOF_B'
[{"op": "down", "replica": "c"}, {"op": "deploy", "limit": 80}]
EOF_B
mkdir -p "$(dirname regressions/2026-12-12-replicas-diverge-after-partial-deploy/invariants.txt)"
cat > regressions/2026-12-12-replicas-diverge-after-partial-deploy/invariants.txt <<'EOF_C'
replicas-agree-on-limits
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Invariant replicas-agree-on-limits holds after every event.",
  "evidence_for": {
   "passing_runs": 4
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"down\", \"replica\": \"c\"}, {\"op\": \"deploy\", \"limit\": 80}]"
  },
  "contradiction_check": {
   "result": "CONFLICT",
   "detail": "the ratified clause R-1 permits what this invariant forbids"
  }
 },
 "missing_signals": [
  {
   "behavior": "replicas-running-different-limits",
   "indistinguishable_from": "load imbalance between replicas",
   "telemetry_kind": "metric",
   "name": "config_generation"
  }
 ],
 "gate_attribution": {
  "gate": "config-diff-check",
  "reason": "config-diff-check declares prod limits equal on every replica and did not run: the hotfix was applied outside a PR."
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
