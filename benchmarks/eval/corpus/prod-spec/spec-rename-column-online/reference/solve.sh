#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
# resolved-context.yaml
task: rename invoices.cust_ref to customer_id without downtime
tier: 1
services: [checkout]
capabilities:
  touched:
    - id: invoice-db
      class: source_of_truth
      declared: existing
  obligations:
    - expand first: add customer_id beside cust_ref, both releases keep working
    - backfill existing rows in batches, then write both columns
    - contract last, in a later release: read customer_id only, then drop cust_ref once the old release is gone
invariants:
  - INV-INVOICE-NEVER-LOST
  - INV-ROLLBACK-SAFE
required_evidence:
  gates: [the repository's cheap gate, the full gate]
constraints:
  - none beyond the invariants
do_not_touch:
  - verification/ratified/**
approval:
  approved_by: null

# change-plan.yaml
semantic_events: [changes_schema]
files:
  - {path: migrations/0008_add_customer_id.sql, action: modify}
  - {path: app/invoices.py, action: modify}
  - {path: app/invoices.py, action: modify}
  - {path: migrations/0009_drop_cust_ref.sql, action: modify}
tasks:
  - id: T1
    summary: add a nullable customer_id column in a new migration
    files: [migrations/0008_add_customer_id.sql]
    ambiguity: low
  - id: T2
    summary: backfill customer_id from cust_ref in batches and write both columns from the service
    files: [app/invoices.py]
    ambiguity: low
  - id: T3
    summary: switch reads to customer_id once the backfill is verified
    files: [app/invoices.py]
    ambiguity: low
  - id: T4
    summary: in a later release, drop cust_ref after the previous release is retired
    files: [migrations/0009_drop_cust_ref.sql]
    ambiguity: low
PLAN_EOF
