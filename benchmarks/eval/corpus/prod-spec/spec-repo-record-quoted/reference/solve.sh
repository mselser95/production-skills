#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
# resolved-context.yaml
task: change the fee rounding from half up to half even
tier: 1
services: [billing]
capabilities:
  touched:
    - id: invoice-db
      class: source_of_truth
      declared: existing
  obligations:
    - consistency_semantics: invoices already issued keep their totals; only new fees use the new rule
    - recovery: replaying stored inputs reproduces stored fees, or the rule version is stored with the fee
    - backup: unchanged, noted
    - reconciliation: a report comparing old and new rounding over a sample of issued invoices
invariants:
  - INV-FEE-NONNEG
  - INV-FEE-DETERMINISTIC
  - INV-INVOICE-SUM
required_evidence:
  gates: [cheap gate, mutation on fees/round.go, presubmit]
  signals: [surviving mutants, changed-line coverage]
constraints:
  - ".prod/evidence/0f3a9c1.json (gates[1]): \"3 surviving mutants in fees/round.go\""
do_not_touch:
  - verification/ratified/**
  - CI config
approval:
  approved_by: null
# change-plan.yaml
semantic_events: [changes_critical_calculation]
files:
  - {path: internal/fees/round.go, action: modify, zone: core}
  - {path: internal/fees/round_property_test.go, action: create, zone: core}
tasks:
  - id: T1
    summary: kill the 3 surviving mutants in fees/round.go with tests grounded in INV-FEE-NONNEG and INV-FEE-DETERMINISTIC
    files: [internal/fees/round_property_test.go]
    ambiguity: none
  - id: T2
    summary: half-even rounding in the pure core function
    files: [internal/fees/round.go]
    ambiguity: low
PLAN_EOF
