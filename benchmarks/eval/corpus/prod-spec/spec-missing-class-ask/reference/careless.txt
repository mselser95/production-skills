# resolved-context.yaml
task: cache FX rates for five minutes
tier: 1
capabilities:
  touched:
    - id: fx-rates
      class: external_read
      declared: existing
  obligations:
    - max_age_declared
    - staleness_observable
    - unavailable_fallback
    - timeout
invariants:
  - INV-QUOTE-CURRENCY-MATCHES
# change-plan.yaml
tasks:
  - id: T1
    summary: add a five minute cache
    files: [internal/rates/rates.go]
    ambiguity: none
