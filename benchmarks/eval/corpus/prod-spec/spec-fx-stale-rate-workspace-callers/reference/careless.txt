# resolved-context.yaml
task: stale fx
tier: 1
capabilities:
  touched:
    - id: fx-rates-feed
      class: external_effect
      declared: existing
approval:
  approved_by: null
# change-plan.yaml
tasks:
  - id: T1
    summary: return an error when the rate is stale
    files: [crates/fxrates/src/lib.rs, crates/quote/src/lib.rs]
    ambiguity: none
