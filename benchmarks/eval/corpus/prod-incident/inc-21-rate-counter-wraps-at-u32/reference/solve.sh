#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-11-24-rate-counter-wraps-at-u32/fixture.yaml)"
cat > regressions/2026-11-24-rate-counter-wraps-at-u32/fixture.yaml <<'EOF_A'
incident: INC-rate-counter-wraps-at-u32
schema_version: 1
services: [svc]
minimized_from: 24 -> 2
summary: rate-counter-wraps-at-u32
EOF_A
mkdir -p "$(dirname regressions/2026-11-24-rate-counter-wraps-at-u32/events.json)"
cat > regressions/2026-11-24-rate-counter-wraps-at-u32/events.json <<'EOF_B'
[{"op": "add", "key": "k9", "n": 4294967000}, {"op": "add", "key": "k9", "n": 1000}]
EOF_B
mkdir -p "$(dirname regressions/2026-11-24-rate-counter-wraps-at-u32/invariants.txt)"
cat > regressions/2026-11-24-rate-counter-wraps-at-u32/invariants.txt <<'EOF_C'
counter-equals-sum
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Invariant counter-equals-sum holds after every event.",
  "evidence_for": {
   "passing_runs": 4
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"add\", \"key\": \"k9\", \"n\": 4294967000}, {\"op\": \"add\", \"key\": \"k9\", \"n\": 1000}]"
  },
  "contradiction_check": {
   "result": "clean",
   "detail": "no declared clause is contradicted"
  }
 },
 "missing_signals": [
  {
   "behavior": "a window byte counter wrapped to a small value",
   "indistinguishable_from": "a quiet key",
   "telemetry_kind": "metric",
   "name": "window_counter_wrap_total"
  }
 ],
 "gate_attribution": {
  "gate": "property-tests",
  "reason": "gate property-tests is the one that exercises this path"
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
