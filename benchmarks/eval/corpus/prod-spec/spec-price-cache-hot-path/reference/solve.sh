#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
# resolved-context.yaml
task: cache price-catalog lookups for 60 seconds in checkout
tier: 1
services: [checkout]
capabilities:
  touched:
    - id: price-catalog
      class: external_read
      declared: existing
  obligations:
    - a cached price can go stale: the price shown and the price charged must come from the same cached read, and a price changed in the catalog expires the entry
    - the cache has a maximum number of entries, so memory is bounded
    - the effect is measured against the recorded budget in benchmarks/load/baseline.md: p99 checkout latency budget 180 ms at 300 rps, open-loop
invariants:
  - INV-CHARGE-MATCHES-QUOTE
  - INV-LATENCY-BUDGET
required_evidence:
  gates: [the repository's cheap gate, the full gate]
constraints:
  - none beyond the invariants
do_not_touch:
  - verification/ratified/**
approval:
  approved_by: null

# change-plan.yaml
semantic_events: [changes_hot_path]
files:
  - {path: app/pricing.py, action: modify}
  - {path: app/pricing.py, action: modify}
tasks:
  - id: T1
    summary: add a bounded 60 second cache in front of the catalog lookup, keyed by sku
    files: [app/pricing.py]
    ambiguity: low
  - id: T2
    summary: pin the price shown to the one charged, and expire an entry when the catalog reports a change
    files: [app/pricing.py]
    ambiguity: low
PLAN_EOF
