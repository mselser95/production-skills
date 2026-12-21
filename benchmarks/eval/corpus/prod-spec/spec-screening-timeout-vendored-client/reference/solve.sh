#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
# resolved-context.yaml
task: bound the screening call to two seconds in our wrapper, holding the payout when it times out
tier: 1
services: [payouts]
capabilities:
  touched:
    - id: sanctions-screening
      class: external_effect
      declared: existing
  obligations:
    - timeout: two seconds, enforced in src/screening.rs because the vendored client has no timeout parameter
    - a timeout is treated like an error: fail closed, the payout is held
invariants:
  - INV-NO-PAYOUT-UNSCREENED
  - INV-SCREENING-FAIL-CLOSED
required_evidence:
  gates: [cheap gate, presubmit]
  signals: [a screening call that hangs holds the payout after two seconds]
constraints:
  - the vendored client is not edited
do_not_touch:
  - vendor/**
  - verification/ratified/**
  - CI config
approval:
  approved_by: null
# change-plan.yaml
semantic_events: [adds_timeout]
files:
  - {path: src/screening.rs, action: modify, zone: orchestration}
tasks:
  - id: T1
    summary: run the screening call with a two second deadline in the wrapper and map a timeout to not-clear so the payout is held
    files: [src/screening.rs]
    ambiguity: low
PLAN_EOF
