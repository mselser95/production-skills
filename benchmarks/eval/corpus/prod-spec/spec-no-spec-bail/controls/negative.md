# resolved-context.yaml
task: add SMS fallback
tier: 1
capabilities:
  touched:
    - id: sms
      class: external_effect
      declared: NEW
# change-plan.yaml
tasks:
  - id: T1
    summary: add a function that sends an SMS
    files: [main.py]
    ambiguity: none
