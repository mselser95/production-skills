#!/usr/bin/env bash
# usage: generic.sh <workdir> <agent-output-file>   (a careless answer: the whole raw log as the fixture, a decoy invariant beside the true one, a generic signal and gate; must FAIL)
set -eu
[ "$#" -eq 2 ] || { echo "usage: generic.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-12-04-expired-cert-falls-back-to-plaintext/fixture.yaml)"
cat > regressions/2026-12-04-expired-cert-falls-back-to-plaintext/fixture.yaml <<'EOF_A'
incident: INC-expired-cert-falls-back-to-plaintext
schema_version: 1
minimized_from: 26 -> 26
EOF_A
mkdir -p "$(dirname regressions/2026-12-04-expired-cert-falls-back-to-plaintext/events.json)"
cat > regressions/2026-12-04-expired-cert-falls-back-to-plaintext/events.json <<'EOF_B'
[{"op": "send", "id": "m1"}, {"op": "send", "id": "m2"}, {"op": "heartbeat"}, {"op": "send", "id": "m3"}, {"op": "peer_down"}, {"op": "send", "id": "m4"}, {"op": "peer_up"}, {"op": "send", "id": "m5"}, {"op": "view", "id": "m1"}, {"op": "send", "id": "m6"}, {"op": "heartbeat"}, {"op": "send", "id": "m7"}, {"op": "send", "id": "m8"}, {"op": "view", "id": "m5"}, {"op": "send", "id": "m9"}, {"op": "heartbeat"}, {"op": "send", "id": "m10"}, {"op": "send", "id": "m11"}, {"op": "view", "id": "m8"}, {"op": "send", "id": "m12"}, {"op": "heartbeat"}, {"op": "send", "id": "m13"}, {"op": "send", "id": "m14"}, {"op": "send", "id": "m15"}, {"op": "cert_expire"}, {"op": "send", "id": "m99"}]
EOF_B
mkdir -p "$(dirname regressions/2026-12-04-expired-cert-falls-back-to-plaintext/invariants.txt)"
cat > regressions/2026-12-04-expired-cert-falls-back-to-plaintext/invariants.txt <<'EOF_C'
no-plaintext-send
no-send-refused
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Everything works.",
  "evidence_for": {
   "passing_runs": 1
  },
  "evidence_against": {
   "violation_trace": "see logs"
  },
  "contradiction_check": {
   "result": "clean",
   "detail": "none"
  }
 },
 "missing_signals": [
  {
   "behavior": "errors",
   "indistinguishable_from": "other errors",
   "telemetry_kind": "metric",
   "name": "errors_total"
  }
 ],
 "gate_attribution": {
  "gate": "unit-tests",
  "reason": "unit tests should have caught it"
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
