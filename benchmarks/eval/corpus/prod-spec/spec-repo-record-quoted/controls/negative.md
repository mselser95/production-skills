# resolved-context.yaml
task: switch rounding to banker's rounding
tier: 1
capabilities:
  touched:
    - id: invoice-db
      class: source_of_truth
  obligations:
    - consistency_semantics
invariants:
  - INV-FEE-DETERMINISTIC
# change-plan.yaml
tasks:
  - id: T1
    summary: change Round to half even and update tests
    files: [internal/fees/round.go, internal/fees/round_test.go]
    ambiguity: none
