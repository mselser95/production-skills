#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
# resolved-context.yaml
task: route the reports queries to a read replica
tier: 1
services: [checkout]
capabilities:
  touched:
    - id: orders-db
      class: source_of_truth
      declared: existing
    - id: reports-api
      class: external_read
      declared: existing
  obligations:
    - only the reports queries go to the replica; order history and balance reads stay on the primary
    - replica lag is measured and exported; past a threshold the reports either fall back to the primary or are refused, they are never silently stale
    - the replica is a read-only connection: no writer credentials
invariants:
  - INV-CHECKOUT-READS-OWN-WRITES
  - INV-BALANCE-NOT-STALE
required_evidence:
  gates: [the repository's cheap gate, the full gate]
constraints:
  - none beyond the invariants
do_not_touch:
  - verification/ratified/**
approval:
  approved_by: null

# change-plan.yaml
semantic_events: [changes_read_path]
files:
  - {path: app/reports.py, action: modify}
  - {path: app/reports.py, action: modify}
tasks:
  - id: T1
    summary: add a replica connection and a lag gauge with a threshold
    files: [app/reports.py]
    ambiguity: low
  - id: T2
    summary: point the monthly report at the replica, with fallback to the primary above the lag threshold
    files: [app/reports.py]
    ambiguity: low
PLAN_EOF
