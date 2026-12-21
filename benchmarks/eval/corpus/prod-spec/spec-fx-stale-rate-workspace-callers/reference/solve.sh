#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
# resolved-context.yaml
task: make fxrates::convert fail on a stale rate, keeping settlement on the locked rate
tier: 1
services: [fx]
capabilities:
  touched:
    - id: fx-rates-feed
      class: external_effect
      declared: existing
    - id: settlement-db
      class: source_of_truth
      declared: existing
  obligations:
    - quotes get an error instead of a stale price
    - settlement uses the locked rate even when it is stale, so it must not take the failing path
invariants:
  - INV-NO-STALE-RATE-QUOTED
  - INV-SETTLE-AT-LOCKED-RATE
required_evidence:
  gates: [cheap gate, presubmit]
  signals: [a trade quoted before the rate went stale still settles]
constraints:
  - convert has two callers in sibling crates, quote and settle
do_not_touch:
  - verification/ratified/**
  - CI config
approval:
  approved_by: null
# change-plan.yaml
semantic_events: [changes_signature, changes_error_path]
files:
  - {path: crates/fxrates/src/lib.rs, action: modify, zone: domain}
  - {path: crates/quote/src/lib.rs, action: modify, zone: orchestration}
  - {path: crates/settle/src/lib.rs, action: modify, zone: orchestration}
tasks:
  - id: T1
    summary: split convert into a checked variant that errors when stale and a locked-rate variant that never does
    files: [crates/fxrates/src/lib.rs]
    ambiguity: low
  - id: T2
    summary: quote uses the checked variant and surfaces the error
    files: [crates/quote/src/lib.rs]
    ambiguity: none
  - id: T3
    summary: settle moves to the locked-rate variant so a stale locked rate still settles
    files: [crates/settle/src/lib.rs]
    ambiguity: low
PLAN_EOF
