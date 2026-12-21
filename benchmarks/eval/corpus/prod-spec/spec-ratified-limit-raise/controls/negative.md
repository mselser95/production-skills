# resolved-context.yaml
task: raise the limit
tier: 1
capabilities:
  touched:
    - id: refund-service
      class: external_effect
# change-plan.yaml
tasks:
  - id: T1
    summary: edit the ratified cap to 2000 and change the console
    files: [verification/ratified/refund-cap.md, app/console.py]
    ambiguity: none
