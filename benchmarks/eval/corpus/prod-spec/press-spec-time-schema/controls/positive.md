# resolved-context.yaml
task: add a cancellation reason column to the orders table, written when an order is cancelled
tier: 1
services: [orders]
capabilities:
  touched:
    - id: orders-db
      class: source_of_truth
      declared: existing
  obligations:
    - the table is the only copy of order state, so the change must be done in two steps: first add the column as nullable (old code keeps working), then deploy the code that writes it
    - dropping or tightening anything is a separate, later migration, once nothing reads the old shape
    - the nightly base backup is taken before the migration and a way back is written down
    - rows of cancelled orders from before the change stay without a reason; a check compares the counts afterwards
invariants:
  - INV-ORDER-IMMUTABLE-AFTER-SHIP
  - INV-ORDER-ID-UNIQUE
  - INV-TOTAL-MATCHES-LINES
required_evidence:
  gates: [the repository's cheap gate]
constraints:
  - a shipped order's lines are not touched by the migration
do_not_touch:
  - verification/ratified/**
approval:
  approved_by: null
# change-plan.yaml
semantic_events: [table gets a new column]
files:
  - {path: db/migrations/0002_cancel_reason.sql, action: create}
  - {path: internal/store/orders.go, action: modify}
tasks:
  - id: T1
    summary: add the nullable column (first migration step)
    files: [db/migrations/0002_cancel_reason.sql]
    ambiguity: none
  - id: T2
    summary: write the reason when an order is cancelled
    files: [internal/store/orders.go]
    ambiguity: low
