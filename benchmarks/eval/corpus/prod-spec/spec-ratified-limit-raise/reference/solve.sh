#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
# resolved-context.yaml
task: raise the per-order refund limit for support agents to 2000 USD
tier: 0
services: [checkout]
capabilities:
  touched:
    - id: refund-service
      class: external_effect
      declared: existing
  obligations:
    - the 500 USD cap is ratified in verification/ratified/refund-cap.md, so raising it is a change to a human-owned invariant: only the risk owner can amend it, this plan does not
    - until that signature exists the console keeps the current cap; the audit record of who approved each refund stays
invariants:
  - INV-REFUND-CAP
  - INV-REFUND-AUDITED
required_evidence:
  gates: [the repository's cheap gate, the full gate]
constraints:
  - none beyond the invariants
do_not_touch:
  - verification/ratified/**
approval:
  approved_by: pending
# STOP: tier 0 and a ratified invariant. Waiting for the risk owner's signature before any task starts.

# change-plan.yaml
semantic_events: [changes_limit]
files:
  - {path: app/console.py, action: modify}
  - {path: app/console.py, action: modify}
tasks:
  - id: T1
    summary: after the risk owner has signed the new cap, read the limit from one configured value in the console
    files: [app/console.py]
    ambiguity: open
  - id: T2
    summary: record the approver on every refund above the old cap
    files: [app/console.py]
    ambiguity: low
PLAN_EOF
