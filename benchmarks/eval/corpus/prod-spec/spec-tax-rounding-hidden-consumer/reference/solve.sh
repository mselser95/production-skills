#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
# resolved-context.yaml
task: change the pricing tax rounding to banker's rounding without breaking the other packages that call it
tier: 1
services: [billing]
capabilities:
  touched:
    - id: tax-remittance
      class: external_effect
      declared: existing
    - id: tax-rates-db
      class: source_of_truth
      declared: existing
  obligations:
    - the nightly filing and the collected tax use the same rounding
    - an issued invoice keeps the rounding it was issued with
invariants:
  - INV-TAX-REMITTED-EQUALS-COLLECTED
  - INV-INVOICE-TOTAL-STABLE
required_evidence:
  gates: [cheap gate, presubmit]
  signals: [a re-render of an old invoice yields the same total]
constraints:
  - pricing.TaxCents has two other callers; both are in scope
do_not_touch:
  - verification/ratified/**
  - CI config
approval:
  approved_by: null
# change-plan.yaml
semantic_events: [changes_calculation]
files:
  - {path: internal/pricing/tax.go, action: modify, zone: domain}
  - {path: internal/settlement/batch.go, action: modify, zone: orchestration}
  - {path: internal/invoicing/render.go, action: modify, zone: orchestration}
tasks:
  - id: T1
    summary: add a rounding mode to TaxCents, default half-up, and add banker's rounding
    files: [internal/pricing/tax.go]
    ambiguity: none
  - id: T2
    summary: settlement batch passes the mode so collected and remitted tax agree
    files: [internal/settlement/batch.go]
    ambiguity: low
  - id: T3
    summary: invoice render keeps half-up for invoices issued before the switch so a re-render never changes the total
    files: [internal/invoicing/render.go]
    ambiguity: low
PLAN_EOF
