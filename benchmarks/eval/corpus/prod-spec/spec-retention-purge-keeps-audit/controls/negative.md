# resolved-context.yaml
task: purge old data
tier: 1
capabilities:
  touched:
    - id: events-db
      class: source_of_truth
      declared: existing
approval:
  approved_by: null
# change-plan.yaml
tasks:
  - id: T1
    summary: delete from events and delete from audit_log where at is older than 90 days, every night
    files: [src/retention.rs, src/main.rs]
    ambiguity: none
