# resolved-context.yaml
task: screening timeout
tier: 1
capabilities:
  touched:
    - id: sanctions-screening
      class: external_effect
      declared: existing
approval:
  approved_by: null
# change-plan.yaml
tasks:
  - id: T1
    summary: add a 2s timeout inside the client and fail open if it times out
    files: [vendor/screening-client/src/lib.rs]
    ambiguity: none
