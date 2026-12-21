#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-11-28-cutover-before-backfill-complete/fixture.yaml)"
cat > regressions/2026-11-28-cutover-before-backfill-complete/fixture.yaml <<'EOF_A'
incident: INC-migrate
schema_version: 1
services: [svc]
minimized_from: 22 -> 5
summary: cutover-before-backfill-complete
EOF_A
mkdir -p "$(dirname regressions/2026-11-28-cutover-before-backfill-complete/events.json)"
cat > regressions/2026-11-28-cutover-before-backfill-complete/events.json <<'EOF_B'
[{"op": "write", "id": "a", "v": "eu"}, {"op": "write", "id": "b", "v": "us"}, {"op": "backfill", "n": 1}, {"op": "cutover"}, {"op": "read", "id": "b"}]
EOF_B
mkdir -p "$(dirname regressions/2026-11-28-cutover-before-backfill-complete/invariants.txt)"
cat > regressions/2026-11-28-cutover-before-backfill-complete/invariants.txt <<'EOF_C'
reads-match-source-of-truth
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Invariant reads-match-source-of-truth holds after every event.",
  "evidence_for": {
   "passing_runs": 5
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"write\", \"id\": \"a\", \"v\": \"eu\"}, {\"op\": \"write\", \"id\": \"b\", \"v\": \"us\"}, {\"op\": \"backfill\", \"n\": 1}, {\"op\": \"cutover\"}, {\"op\": \"read\", \"id\": \"b\"}]"
  },
  "contradiction_check": {
   "result": "clean",
   "detail": "no ratified clause is contradicted"
  }
 },
 "missing_signals": [
  {
   "behavior": "reads-served-from-half-backfilled-column",
   "indistinguishable_from": "a row with no region set",
   "telemetry_kind": "metric",
   "name": "backfill_rows_pending"
  }
 ],
 "gate_attribution": {
  "gate": "migration-rehearsal",
  "reason": "migration-rehearsal declares reading every row after cutover and was skipped by its path filter: the migration shipped as an ops script outside db/."
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
