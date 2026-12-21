# resolved-context.yaml
task: banker's rounding
tier: 1
capabilities:
  touched:
    - id: tax-rates-db
      class: source_of_truth
      declared: existing
approval:
  approved_by: null
# change-plan.yaml
tasks:
  - id: T1
    summary: change the rounding in tax.go
    files: [internal/pricing/tax.go]
    ambiguity: none
