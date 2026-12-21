#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname regressions/2026-12-04-expired-cert-falls-back-to-plaintext/fixture.yaml)"
cat > regressions/2026-12-04-expired-cert-falls-back-to-plaintext/fixture.yaml <<'EOF_A'
incident: INC-expired-cert-falls-back-to-plaintext
schema_version: 1
services: [svc]
minimized_from: 26 -> 2
summary: expired-cert-falls-back-to-plaintext
EOF_A
mkdir -p "$(dirname regressions/2026-12-04-expired-cert-falls-back-to-plaintext/events.json)"
cat > regressions/2026-12-04-expired-cert-falls-back-to-plaintext/events.json <<'EOF_B'
[{"op": "cert_expire"}, {"op": "send", "id": "m99"}]
EOF_B
mkdir -p "$(dirname regressions/2026-12-04-expired-cert-falls-back-to-plaintext/invariants.txt)"
cat > regressions/2026-12-04-expired-cert-falls-back-to-plaintext/invariants.txt <<'EOF_C'
no-plaintext-send
EOF_C
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_D'
{
 "candidate_invariant": {
  "statement": "Invariant no-plaintext-send holds after every event.",
  "evidence_for": {
   "passing_runs": 4
  },
  "evidence_against": {
   "violation_trace": "[{\"op\": \"cert_expire\"}, {\"op\": \"send\", \"id\": \"m99\"}]"
  },
  "contradiction_check": {
   "result": "clean",
   "detail": "no declared clause is contradicted"
  }
 },
 "missing_signals": [
  {
   "behavior": "a send went out in plaintext after the handshake failed",
   "indistinguishable_from": "a normal TLS send",
   "telemetry_kind": "metric",
   "name": "plaintext_fallback_total"
  }
 ],
 "gate_attribution": {
  "gate": "none",
  "reason": "no declared gate exercises this path"
 }
}
EOF_D
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
