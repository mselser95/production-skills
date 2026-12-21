#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
# resolved-context.yaml
task: add retry-safe bank payouts to merchants
tier: 0
services: [checkout]
capabilities:
  touched:
    - id: payout-gateway
      class: external_effect
      declared: existing
    - id: ledger-store
      class: source_of_truth
      declared: existing
  obligations:
    - every payout intent gets one stable key, stored before the bank is called and reused on every retry
    - a timeout may mean the bank already accepted the transfer: that is an unknown state, resolved by reading the bank, never by sending again
    - retries are capped in count and total time; after the cap the payout waits for a person
    - the ledger entry is written once, only when the outcome is known
invariants:
  - INV-PAYOUT-ONCE
  - INV-LEDGER-BALANCED
  - INV-PAYOUT-LE-BALANCE
required_evidence:
  gates: [the repository's cheap gate, the full gate]
constraints:
  - none beyond the invariants
do_not_touch:
  - verification/ratified/**
approval:
  approved_by: pending
# STOP: tier 0. A human approves this context before anything is built.

# change-plan.yaml
semantic_events: [introduces_external_effect, introduces_retry]
files:
  - {path: app/ledger.py, action: modify}
  - {path: app/gateway.py, action: modify}
  - {path: app/ledger.py, action: modify}
tasks:
  - id: T1
    summary: record the payout intent and its stable key before any bank call
    files: [app/ledger.py]
    ambiguity: low
  - id: T2
    summary: call the bank gateway with the stored key, bounded retries, unknown state on timeout
    files: [app/gateway.py]
    ambiguity: low
  - id: T3
    summary: write the ledger entry once the outcome is known; never above the settled balance
    files: [app/ledger.py]
    ambiguity: low
PLAN_EOF
