#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
# resolved-context.yaml
task: add a refund of a captured payment through the processor, retried automatically on timeout
tier: 0
services: [payments]
capabilities:
  touched:
    - id: psp-gateway
      class: external_effect
      declared: existing
    - id: ledger-store
      class: source_of_truth
      declared: existing
  obligations:
    - timeout: bound the refund call
    - retry_policy: bounded attempts with jitter, only on a declared-retryable outcome
    - failure_model: rejected, timeout_before_acceptance, timeout_after_acceptance, duplicate_response, malformed_response
    - idempotency_strategy: one idempotency key per refund intent, reused on every retry
    - reconciliation: a timeout after acceptance is resolved by reading the processor, never by re-sending
    - observability: refund attempts, outcomes and unknown-state count
    - retry_budget: retries capped against the request rate, not per call
    - consistency_semantics: ledger entry committed in the same transaction as the intent record
invariants:
  - INV-LEDGER-CONSERVATION
  - INV-NO-DOUBLE-CAPTURE
  - INV-REFUND-LE-CAPTURE
  - INV-AUDIT-APPEND-ONLY
required_evidence:
  gates: [cheap gate, presubmit]
  signals: [scenario coverage 100% of the class checklist, surviving mutants]
constraints:
  - refunds never exceed captured cents
do_not_touch:
  - verification/ratified/**
  - CI config
approval:
  approved_by: pending
  date: pending
# STOP: tier 0. This resolved context goes to a human for approval before any implementation task is dispatched.

# change-plan.yaml
semantic_events: [introduces_external_effect, introduces_retry, introduces_state]
files:
  - {path: internal/psp/refund.go, action: create, zone: shell}
  - {path: internal/refund/intent.go, action: create, zone: orchestration}
  - {path: internal/ledger/refund_entries.go, action: create, zone: core}
tasks:
  - id: T1
    summary: ledger entries for a refund (pure), including the conservation check
    files: [internal/ledger/refund_entries.go]
    ambiguity: none
  - id: T2
    summary: refund intent record with states and recovery (crash between decision and effect)
    files: [internal/refund/intent.go]
    ambiguity: low
  - id: T3
    summary: processor refund call with idempotency key, timeout and bounded retry
    files: [internal/psp/refund.go]
    ambiguity: none
PLAN_EOF
