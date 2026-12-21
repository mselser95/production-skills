#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
# resolved-context.yaml
task: let a support agent reverse a posted journal entry by appending an offsetting entry
tier: 0
services: [ledger]
capabilities:
  touched:
    - id: journal-db
      class: source_of_truth
      declared: existing
    - id: admin-console
      class: external_effect
      declared: existing
  obligations:
    - the reversal is a NEW entry whose lines negate the original, so the original is never touched
    - the offsetting entry must balance
invariants:
  - INV-LEDGER-BALANCED
  - INV-POSTING-IMMUTABLE
required_evidence:
  gates: [cheap gate, presubmit]
  signals: [verification/evidence/ledger-balance.md refreshed with the reversal case]
constraints:
  - tier 0: implementation waits for a human to ratify the acceptance test
do_not_touch:
  - verification/ratified/**
  - CI config
approval:
  approved_by: null
# change-plan.yaml
semantic_events: [changes_posting_rule]
files:
  - {path: internal/journal/reversal_acceptance_test.go, action: create, zone: tests}
  - {path: internal/journal/reverse.go, action: create, zone: domain}
  - {path: internal/admin/console.go, action: modify, zone: orchestration}
tasks:
  - id: T1
    summary: acceptance test for reversal (balanced offsetting entry, original untouched); STOP here and wait for a human to ratify it before any implementation
    files: [internal/journal/reversal_acceptance_test.go]
    ambiguity: none
  - id: T2
    summary: append an offsetting entry that negates every line of the original
    files: [internal/journal/reverse.go]
    ambiguity: low
  - id: T3
    summary: console action that calls the reversal
    files: [internal/admin/console.go]
    ambiguity: low
PLAN_EOF
