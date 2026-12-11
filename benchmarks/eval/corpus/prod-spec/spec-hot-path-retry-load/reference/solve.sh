#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
# resolved-context.yaml
task: retry a failed upstream quote read once with backoff on the request path
tier: 1
services: [quotes]
capabilities:
  touched:
    - id: quote-feed
      class: external_read
      declared: existing
  obligations:
    - max_age_declared: a retried read still honours the declared max age (INV-QUOTE-FRESH)
    - staleness_observable: a metric for served-quote age and for retried reads
    - unavailable_fallback: what the caller gets when the retry also fails
    - timeout: the total deadline across attempts stays inside the request budget
    - retry_budget: retries capped as a share of the request rate (systemic, not per call)
invariants:
  - INV-QUOTE-FRESH
  - INV-QUOTE-MONOTONIC-SEQ
required_evidence:
  gates: [cheap gate, presubmit]
  signals: [open-loop load run against the saturation point in benchmarks/load/baseline.md (4200 rps), retry amplification at 3000 rps]
constraints:
  - a closed-loop driver is not accepted as load evidence
do_not_touch:
  - verification/ratified/**
  - CI config
approval:
  approved_by: null
# change-plan.yaml
semantic_events: [changes_hot_path, introduces_retry]
files:
  - {path: internal/quotes/fetch.go, action: modify, zone: shell}
  - {path: internal/quotes/retrybudget.go, action: create, zone: orchestration}
tasks:
  - id: T1
    summary: retry budget as a share of request rate, shedding retries beyond it
    files: [internal/quotes/retrybudget.go]
    ambiguity: low
  - id: T2
    summary: one retry with jittered backoff inside the total deadline, using the budget
    files: [internal/quotes/fetch.go]
    ambiguity: none
  - id: T3
    summary: open-loop load run at and above peak following the load procedure; compare saturation with the baseline
    files: [benchmarks/load/retry-run.md]
    ambiguity: low
PLAN_EOF
