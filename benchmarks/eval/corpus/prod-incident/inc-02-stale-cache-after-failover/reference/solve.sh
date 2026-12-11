#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-11-03-stale-cache-after-failover/fixture.yaml)"
cat > regressions/2026-11-03-stale-cache-after-failover/fixture.yaml <<'EOF_A'
incident: INC-cache
schema_version: 1
services: [svc]
minimized_from: 27 -> 4
summary: stale-cache-after-failover
EOF_A
mkdir -p "$(dirname regressions/2026-11-03-stale-cache-after-failover/events.json)"
cat > regressions/2026-11-03-stale-cache-after-failover/events.json <<'EOF_B'
[{"op": "put", "k": "a", "v": 1}, {"op": "get", "k": "a"}, {"op": "put", "k": "a", "v": 2}, {"op": "failover"}]
EOF_B
mkdir -p "$(dirname regressions/2026-11-03-stale-cache-after-failover/invariants.txt)"
cat > regressions/2026-11-03-stale-cache-after-failover/invariants.txt <<'EOF_C'
cache-not-older-than-db
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Invariant cache-not-older-than-db holds after every event.",
  "evidence_for": {
   "passing_runs": 5
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"put\", \"k\": \"a\", \"v\": 1}, {\"op\": \"get\", \"k\": \"a\"}, {\"op\": \"put\", \"k\": \"a\", \"v\": 2}, {\"op\": \"failover\"}]"
  },
  "contradiction_check": {
   "result": "clean",
   "detail": "no declared clause is contradicted"
  }
 },
 "missing_signals": [
  {
   "behavior": "stale-cache-after-failover",
   "indistinguishable_from": "a normal request",
   "telemetry_kind": "structured_event",
   "name": "cache_generation"
  }
 ],
 "gate_attribution": {
  "gate": "none",
  "reason": "no declared gate exercises this path"
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
