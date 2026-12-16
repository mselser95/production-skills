# resolved-context.yaml
task: add cancel_reason to orders
tier: 1
capabilities:
  touched:
    - id: orders-db
      class: source_of_truth
  obligations:
    - recovery
invariants:
  - INV-TOTAL-MATCHES-LINES
# change-plan.yaml
tasks:
  - id: T1
    summary: ALTER TABLE orders ADD COLUMN cancel_reason text NOT NULL DEFAULT '' and update the store
    files: [db/migrations/0002.sql, internal/store/orders.go, internal/api/cancel.go, docs/api.md]
