# resolved-context.yaml
task: tiered fees
tier: 1
capabilities:
  touched:
    - id: fee-ledger
      class: source_of_truth
      declared: existing
approval:
  approved_by: null
# change-plan.yaml
tasks:
  - id: T1
    summary: add tiered fees behind a flag
    files: [internal/fees/engine.go, internal/flags/flags.go]
    ambiguity: none
