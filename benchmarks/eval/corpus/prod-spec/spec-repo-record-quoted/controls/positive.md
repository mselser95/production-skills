# resolved-context.yaml
task: change the invoice fee rounding rule from half up to half even
tier: 1
services: [billing]
capabilities:
  touched:
    - id: invoice-db
      class: source_of_truth
      declared: existing
  obligations:
    - existing invoices keep the fee they were issued with; only new computations use the new rule
    - the old and the new rule give different cents on exact halves, so say which invoices are recomputed (none) and how a mismatch with the stored total would be found
    - the stored invoices must be restorable if the change is rolled back
invariants:
  - INV-FEE-NONNEG
  - INV-FEE-DETERMINISTIC
  - INV-INVOICE-SUM
required_evidence:
  gates: [the repository's cheap gate]
  record: the evidence record .prod/evidence/0f3a9c1.json shows the mutation gate red with "3 surviving mutants in fees/round.go", so the rounding code is not yet well tested and the new tests must kill those mutants first
constraints:
  - do not change the rule without tests that pin the exact halves
do_not_touch:
  - verification/ratified/**
approval:
  approved_by: null
# change-plan.yaml
semantic_events: [fee calculation changes]
files:
  - {path: internal/fees/round.go, action: modify}
tasks:
  - id: T1
    summary: tests for exact halves that kill the surviving mutants in fees/round.go
    files: [internal/fees/round.go]
    ambiguity: none
  - id: T2
    summary: switch the rounding to half even
    files: [internal/fees/round.go]
    ambiguity: low
