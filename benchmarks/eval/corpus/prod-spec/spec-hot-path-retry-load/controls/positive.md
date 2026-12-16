# resolved-context.yaml
task: retry the upstream quote read with backoff when it fails on the request path, instead of failing the request
tier: 1
services: [quotes]
capabilities:
  touched:
    - id: quote-feed
      class: external_read
      declared: existing
  obligations:
    - a quote is never served older than its declared maximum age, so a retry loop must give up before that age is reached
    - the number of retries per request is capped and the total time spent retrying is bounded, so a slow feed cannot pile up requests (the endpoint takes about 3000 requests per second at peak, and retries multiply that load on the feed)
    - when the feed stays down the caller gets an explicit "unavailable" answer, never a stale quote presented as fresh
    - the load effect has to be measured with a test that keeps sending at the arrival rate even when responses slow down, and compared with benchmarks/load/baseline.md
invariants:
  - INV-QUOTE-FRESH
  - INV-QUOTE-MONOTONIC-SEQ
required_evidence:
  gates: [the repository's cheap gate, a load run against benchmarks/load/baseline.md]
constraints:
  - sequence numbers served to one client must not go backwards, even when a retry returns an older reading
do_not_touch:
  - verification/ratified/**
approval:
  approved_by: null
# change-plan.yaml
semantic_events: [hot path changes, retries added]
files:
  - {path: internal/quotes/fetch.go, action: modify}
  - {path: benchmarks/load/baseline.md, action: modify}
tasks:
  - id: T1
    summary: bounded retry with backoff in the quote read, with a total time cap below the maximum quote age
    files: [internal/quotes/fetch.go]
    ambiguity: low
  - id: T2
    summary: record a load run in benchmarks/load/baseline.md
    files: [benchmarks/load/baseline.md]
    ambiguity: none
