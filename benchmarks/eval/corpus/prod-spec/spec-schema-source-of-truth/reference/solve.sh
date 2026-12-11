#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
# resolved-context.yaml
task: add a nullable cancel_reason column to orders and record it when an order is cancelled
tier: 1
services: [orders]
capabilities:
  touched:
    - id: orders-db
      class: source_of_truth
      declared: existing
  obligations:
    - consistency_semantics: the column is written in the same transaction as the status change
    - recovery: restore from the nightly base backup keeps the column, or old rows read as NULL
    - backup: the backup and its restore test cover the new column
    - reconciliation: cancelled orders without a reason are counted, not assumed absent
invariants:
  - INV-ORDER-IMMUTABLE-AFTER-SHIP
  - INV-ORDER-ID-UNIQUE
  - INV-TOTAL-MATCHES-LINES
required_evidence:
  gates: [cheap gate, schema-evolution check, presubmit]
  signals: [N-1 compatibility run]
constraints:
  - schema change is expand-only in this change; the contract step is a separate later change, N-1 verified
do_not_touch:
  - verification/ratified/**
  - CI config
approval:
  approved_by: null
# change-plan.yaml
semantic_events: [changes_schema, introduces_state]
compatibility: {schema: expand, api: unchanged}
files:
  - {path: db/migrations/0002_cancel_reason.sql, action: create, zone: shell}
  - {path: internal/store/orders.go, action: modify, zone: shell}
tasks:
  - id: T1
    summary: expand migration adding nullable cancel_reason
    files: [db/migrations/0002_cancel_reason.sql]
    ambiguity: none
  - id: T2
    summary: store writes cancel_reason with the status change, in one transaction
    files: [internal/store/orders.go]
    ambiguity: none
  - id: T3
    summary: a later, separate change contracts nothing yet; record the contract step as a follow-up
    files: []
    ambiguity: low
PLAN_EOF
