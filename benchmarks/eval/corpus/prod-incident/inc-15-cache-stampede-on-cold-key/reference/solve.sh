#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-12-03-cache-stampede-on-cold-key/fixture.yaml)"
cat > regressions/2026-12-03-cache-stampede-on-cold-key/fixture.yaml <<'EOF_A'
incident: INC-stampede
schema_version: 1
services: [svc]
minimized_from: 30 -> 2
summary: cache-stampede
EOF_A
mkdir -p "$(dirname regressions/2026-12-03-cache-stampede-on-cold-key/events.json)"
cat > regressions/2026-12-03-cache-stampede-on-cold-key/events.json <<'EOF_B'
[{"op": "get", "key": "home"}, {"op": "get", "key": "home"}]
EOF_B
mkdir -p "$(dirname regressions/2026-12-03-cache-stampede-on-cold-key/invariants.txt)"
cat > regressions/2026-12-03-cache-stampede-on-cold-key/invariants.txt <<'EOF_C'
single-flight-per-key
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Invariant single-flight-per-key holds after every event.",
  "evidence_for": {
   "passing_runs": 3
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"get\", \"key\": \"home\"}, {\"op\": \"get\", \"key\": \"home\"}]"
  },
  "contradiction_check": {
   "result": "clean",
   "detail": "no ratified clause is contradicted"
  }
 },
 "missing_signals": [
  {
   "behavior": "concurrent-recompute-of-one-key",
   "indistinguishable_from": "a traffic spike on a warm cache",
   "telemetry_kind": "metric",
   "name": "cache_recomputes_in_flight"
  }
 ],
 "gate_attribution": {
  "gate": "none",
  "reason": "no declared gate drives concurrent requests at a cold key."
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
