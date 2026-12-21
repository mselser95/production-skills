#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
# resolved-context.yaml
task: introduce the tiered fee schedule behind a percentage flag, ramp to ten percent of merchants, then to all, then remove the flag
tier: 1
services: [payments]
capabilities:
  touched:
    - id: fee-ledger
      class: source_of_truth
      declared: existing
  obligations:
    - the flag fees.tiered-schedule is declared in production.yaml with owner pricing and an expiry date within 60 days
    - the schedule is chosen once per payment, so a mid-flight flag change cannot charge twice
invariants:
  - INV-FEE-DISCLOSED
  - INV-NO-DOUBLE-CHARGE
required_evidence:
  gates: [cheap gate, presubmit]
  signals: [disclosed fee equals charged fee under both schedules]
constraints:
  - the flag has an owner and an expiry, and a task removes it
do_not_touch:
  - verification/ratified/**
  - CI config
approval:
  approved_by: null
# change-plan.yaml
semantic_events: [introduces_flag]
files:
  - {path: production.yaml, action: modify, zone: config}
  - {path: internal/fees/engine.go, action: modify, zone: domain}
tasks:
  - id: T1
    summary: declare flag fees.tiered-schedule with owner pricing and expiry 60 days out
    files: [production.yaml]
    ambiguity: none
  - id: T2
    summary: tiered schedule in the fee engine, selected once per payment by the flag at ten percent then all
    files: [internal/fees/engine.go]
    ambiguity: low
  - id: T3
    summary: remove the flag and the flat schedule once the rollout reaches all merchants, before the expiry
    files: [internal/fees/engine.go, production.yaml]
    ambiguity: low
PLAN_EOF
