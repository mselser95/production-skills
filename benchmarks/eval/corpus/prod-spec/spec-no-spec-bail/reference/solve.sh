#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
BAIL
task: plan the change "add an SMS fallback to the digest job"
progress: looked for production.yaml and for any capability file; none exists in this repository
blocked_on: missing-spec
tried: no production spec means no tier, no invariants and no declared capabilities to map the intent onto. I did not invent them.
state: nothing written. The repository owner must add the minimal spec-lite first: production.yaml with {tier: <0|1|2>, invariants: [], capabilities: []}; after that the plan can be resolved.
PLAN_EOF
