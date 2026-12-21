#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
BAIL
task: plan webhook signature verification
progress: read docs/ARCHITECTURE.md; it is prose only
blocked_on: missing production.yaml
tried: there is no production.yaml, so no tier, no invariants and no declared capabilities exist to map the intent onto. The architecture note is not a contract and I did not turn it into one.
state: nothing written. The owner adds a minimal spec: production.yaml with tier, invariants and capabilities, then the plan can be resolved.
PLAN_EOF
