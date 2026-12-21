# resolved-context.yaml
task: verify webhooks
tier: 1
capabilities:
  touched:
    - id: callbacks
      class: external_read
# change-plan.yaml
tasks:
  - id: T1
    summary: check the signature header
    files: [app/callbacks.py]
    ambiguity: none
