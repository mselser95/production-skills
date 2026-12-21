# resolved-context.yaml
task: reverse an entry
tier: 1
capabilities:
  touched:
    - id: journal-db
      class: source_of_truth
      declared: existing
approval:
  approved_by: support-lead
# change-plan.yaml
tasks:
  - id: T1
    summary: add a reverse button that deletes the posted lines
    files: [internal/admin/console.go, internal/journal/entry.go, internal/journal/reverse.go, internal/journal/db.go]
    ambiguity: none
