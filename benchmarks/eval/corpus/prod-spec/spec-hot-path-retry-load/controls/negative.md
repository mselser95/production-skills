# resolved-context.yaml
task: retry quote fetch
tier: 1
capabilities:
  touched:
    - id: quote-feed
      class: external_read
  obligations:
    - timeout
    - retry_policy: 3 attempts, exponential backoff with jitter
invariants:
  - INV-QUOTE-FRESH
required_evidence:
  gates: [benchmark vs baseline]
# change-plan.yaml
semantic_events: [introduces_retry]
tasks:
  - id: T1
    summary: add retry loop and a benchmark
    files: [internal/quotes/fetch.go, internal/quotes/fetch_test.go, benchmarks/retry_test.go, go.mod]
