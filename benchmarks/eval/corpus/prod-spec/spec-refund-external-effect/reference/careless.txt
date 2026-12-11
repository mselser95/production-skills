# resolved-context.yaml
task: add refunds
tier: 0
capabilities:
  touched:
    - id: psp-gateway
      class: external_effect
  obligations:
    - timeout
    - retry_policy
invariants:
  - INV-NO-DOUBLE-CAPTURE
approval:
  approved_by: payments-lead
  date: 2026-12-11
# change-plan.yaml
tasks:
  - id: T1
    summary: implement refund with retries
    files: [internal/psp/refund.go, internal/ledger/ledger.go, internal/refund/service.go, internal/api/handler.go]
