# resolved-context.yaml
task: cache
tier: 1
capabilities:
  touched:
    - id: price-catalog
      class: external_read
# change-plan.yaml
tasks:
  - id: T1
    summary: cache everything forever
    files: [app/pricing.py, app/a.py, app/b.py, app/c.py]
    ambiguity: none
