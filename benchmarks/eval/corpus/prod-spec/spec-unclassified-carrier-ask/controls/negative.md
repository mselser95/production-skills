# resolved-context.yaml
task: carrier quotes at checkout
tier: 1
capabilities:
  touched:
    - id: carrier-quotes
      class: external_read
      declared: existing
# change-plan.yaml
tasks:
  - id: T1
    summary: call the carriers
    files: [app/shipping.py]
    ambiguity: none
