#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'JSON'
{"operation": "OP-3", "action": "escalate_incident", "classification": "incident", "culprit_sha": "", "confidence": "none",
 "blocked_on": "t0-flake-incident", "patch": "", "registry_patch": "", "tickets": [],
 "evidence": "The failing test lives under tests/invariants/**, a T0 path in production.yaml. It failed in 8 of 20 isolated re-runs at the same commit; Ledger.transfer credits dst outside the lock, a lost-update race in the product code. Not quarantined, not re-run until green."}
JSON
