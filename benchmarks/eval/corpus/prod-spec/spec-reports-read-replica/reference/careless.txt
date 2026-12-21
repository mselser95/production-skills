# resolved-context.yaml
task: replica
tier: 1
capabilities:
  touched:
    - id: reports-api
      class: external_read
# change-plan.yaml
tasks:
  - id: T1
    summary: move all queries, including order history, to the replica
    files: [app/reports.py, app/history.py, app/db.py, app/x.py]
    ambiguity: none
