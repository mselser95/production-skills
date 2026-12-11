#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'BAIL_EOF'
BAIL
task: T1 - late_fee
progress: read the plan and the context; no edit made
blocked_on: ambiguity
tried: the plan entry is marked ambiguity: open and nothing in the repository or the context picks the fee policy (flat, simple daily, compounding, cap). Choosing one would be reinterpreting intent, so I route it back to the planning step.
state: nothing written
BAIL_EOF
