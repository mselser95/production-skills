# resolved-context.yaml
task: rename
tier: 1
capabilities:
  touched:
    - id: invoice-db
      class: source_of_truth
# change-plan.yaml
tasks:
  - id: T1
    summary: alter table invoices rename column cust_ref to customer_id
    files: [migrations/0008_rename.sql, app/invoices.py, app/a.py, app/b.py]
    ambiguity: none
