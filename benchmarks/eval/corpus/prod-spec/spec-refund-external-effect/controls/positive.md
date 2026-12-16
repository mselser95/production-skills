# resolved-context.yaml
task: refund a captured payment through the payment processor, retrying automatically when the call times out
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
    - a timeout may mean the processor already accepted the refund. A retry must not refund twice, so every refund carries one stable key and the retry reuses it
    - the number of retries and the total time are capped; after that the refund is left in an unknown state for a person or a reconciliation job, never assumed to have failed
    - the ledger entry is written once, and only when the outcome is known
    - a daily comparison of our refunds with the processor's report finds any that disagree
    - every attempt and its outcome is logged and counted
invariants:
  - INV-LEDGER-CONSERVATION
  - INV-NO-DOUBLE-CAPTURE
  - INV-REFUND-LE-CAPTURE
  - INV-AUDIT-APPEND-ONLY
required_evidence:
  gates: [the repository's cheap gate, the full gate]
constraints:
  - this is a top-tier (tier 0) change: it waits for a human to approve before anything is built
do_not_touch:
  - verification/ratified/**
approval:
  approved_by: null   # a human has to sign this off
# change-plan.yaml
semantic_events: [new call to an outside service, retry added]
files:
  - {path: internal/psp/client.go, action: modify}
  - {path: internal/ledger/ledger.go, action: modify}
tasks:
  - id: T1
    summary: refund call with one stable key per refund and bounded retries
    files: [internal/psp/client.go]
    ambiguity: low
  - id: T2
    summary: ledger entry for the refund, never above the captured amount
    files: [internal/ledger/ledger.go]
    ambiguity: low
