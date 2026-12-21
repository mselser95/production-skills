# resolved-context.yaml
task: events
tier: 1
capabilities:
  touched:
    - id: orders-db
      class: source_of_truth
# change-plan.yaml
tasks:
  - id: T1
    summary: read every event into memory and set the state
    files: [app/consumer.py, app/orders.py, app/a.py, app/b.py]
    ambiguity: none
