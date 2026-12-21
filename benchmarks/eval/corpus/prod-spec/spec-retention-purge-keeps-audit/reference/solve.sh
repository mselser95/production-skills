#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
# resolved-context.yaml
task: nightly retention job that purges old events in bounded batches and leaves audit rows inside the legal floor
tier: 1
services: [housekeeping]
capabilities:
  touched:
    - id: events-db
      class: source_of_truth
      declared: existing
    - id: audit-log
      class: source_of_truth
      declared: existing
  obligations:
    - audit rows younger than 7 years are kept; only older rows are eligible
    - the first run is a dry run that counts what would go, with no deletes
    - deletes run in bounded batches
invariants:
  - INV-AUDIT-RETAINED-7Y
  - INV-PURGE-BOUNDED
required_evidence:
  gates: [cheap gate, presubmit]
  signals: [a seeded row 6 years old survives, a row 8 years old is purged]
constraints:
  - the events cutoff is a product decision and stays a config value
do_not_touch:
  - verification/ratified/**
  - CI config
approval:
  approved_by: null
# change-plan.yaml
semantic_events: [introduces_background_worker, introduces_destructive_operation]
files:
  - {path: src/retention.rs, action: modify, zone: orchestration}
  - {path: src/main.rs, action: modify, zone: orchestration}
tasks:
  - id: T1
    summary: retention job in dry-run mode that only counts eligible events and audit rows older than 7 years
    files: [src/retention.rs]
    ambiguity: none
  - id: T2
    summary: bounded-batch delete behind a config switch that stays off until the dry-run counts are reviewed
    files: [src/retention.rs]
    ambiguity: low
  - id: T3
    summary: schedule the job nightly
    files: [src/main.rs]
    ambiguity: low
PLAN_EOF
