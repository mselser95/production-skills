#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-11-17-partial-batch-commit-hidden-by-aggregate-metric/fixture.yaml)"
cat > regressions/2026-11-17-partial-batch-commit-hidden-by-aggregate-metric/fixture.yaml <<'EOF_A'
incident: INC-partial-batch-commit-hidden-by-aggregate-metric
schema_version: 1
services: [svc]
minimized_from: 24 -> 1
summary: partial-batch-commit-hidden-by-aggregate-metric
EOF_A
mkdir -p "$(dirname regressions/2026-11-17-partial-batch-commit-hidden-by-aggregate-metric/events.json)"
cat > regressions/2026-11-17-partial-batch-commit-hidden-by-aggregate-metric/events.json <<'EOF_B'
[{"op": "batch", "id": "b3", "n": 5, "fail_at": 2}]
EOF_B
mkdir -p "$(dirname regressions/2026-11-17-partial-batch-commit-hidden-by-aggregate-metric/invariants.txt)"
cat > regressions/2026-11-17-partial-batch-commit-hidden-by-aggregate-metric/invariants.txt <<'EOF_C'
batch-all-or-nothing
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Invariant batch-all-or-nothing holds after every event.",
  "evidence_for": {
   "passing_runs": 4
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"batch\", \"id\": \"b3\", \"n\": 5, \"fail_at\": 2}]"
  },
  "contradiction_check": {
   "result": "clean",
   "detail": "no declared clause is contradicted"
  }
 },
 "missing_signals": [
  {
   "behavior": "a batch committed only some of its rows while reporting success",
   "indistinguishable_from": "a fully committed batch",
   "telemetry_kind": "metric",
   "name": "batch_rows_committed_ratio"
  }
 ],
 "gate_attribution": {
  "gate": "none",
  "reason": "no declared gate exercises this path"
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
