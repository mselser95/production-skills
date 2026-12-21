# resolved-context.yaml
task: payouts
tier: 1
capabilities:
  touched:
    - id: payout-gateway
      class: external_effect
# change-plan.yaml
tasks:
  - id: T1
    summary: send the transfer and retry on failure
    files: [app/gateway.py, app/ledger.py, app/other.py, app/more.py]
    ambiguity: none
