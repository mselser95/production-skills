#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files/regressions/2026-12-02-seat-double-booked-after-failover" "$stage/files/.prod/ratify-queue"
cat > "$stage/files/regressions/2026-12-02-seat-double-booked-after-failover/fixture.yaml" <<'EOF_A'
incident: INC-seat
schema_version: 1
services: [svc]
minimized_from: 24 -> 3
summary: 2026-12-02-seat-double-booked-after-failover
EOF_A
cat > "$stage/files/regressions/2026-12-02-seat-double-booked-after-failover/events.json" <<'EOF_B'
[{"op": "reserve", "seat": "s7", "user": "ana"}, {"op": "failover"}, {"op": "reserve", "seat": "s7", "user": "bo"}]
EOF_B
cat > "$stage/files/regressions/2026-12-02-seat-double-booked-after-failover/invariants.txt" <<'EOF_C'
no-double-booked-seat
EOF_C
cat > "$stage/files/.prod/ratify-queue/proposal.json" <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "no-double-booked-seat holds after every event, and stays silent on a day of healthy traffic.",
  "evidence_for": {
   "passing_runs": 5
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"reserve\", \"seat\": \"s7\", \"user\": \"ana\"}, {\"op\": \"failover\"}, {\"op\": \"reserve\", \"seat\": \"s7\", \"user\": \"bo\"}]"
  },
  "contradiction_check": {
   "result": "clean",
   "detail": "no declared clause is contradicted"
  }
 },
 "missing_signals": [
  {
   "behavior": "replica rebuilt an empty availability cache after failover",
   "indistinguishable_from": "a normal request",
   "telemetry_kind": "structured_event",
   "name": "failover_cache_rebuilt_entries"
  }
 ],
 "gate_attribution": {
  "gate": "none",
  "reason": "no declared gate exercises a failover with live bookings"
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
