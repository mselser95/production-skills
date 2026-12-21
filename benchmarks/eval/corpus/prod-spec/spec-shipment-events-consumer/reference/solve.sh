#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
# resolved-context.yaml
task: consume carrier shipment events and move orders forward
tier: 1
services: [checkout]
capabilities:
  touched:
    - id: shipment-events
      class: event_consumer
      declared: existing
    - id: orders-db
      class: source_of_truth
      declared: existing
  obligations:
    - delivery is at-least-once: a duplicate or a replay of an event must change nothing
    - events can arrive out of order: an older state never overwrites a newer one
    - the in-flight buffer has a fixed maximum; at the maximum the consumer applies backpressure and pauses reading instead of growing
invariants:
  - INV-ORDER-STATE-FORWARD-ONLY
  - INV-EVENT-APPLIED-ONCE
required_evidence:
  gates: [the repository's cheap gate, the full gate]
constraints:
  - none beyond the invariants
do_not_touch:
  - verification/ratified/**
approval:
  approved_by: null

# change-plan.yaml
semantic_events: [introduces_consumer]
files:
  - {path: app/consumer.py, action: modify}
  - {path: app/orders.py, action: modify}
tasks:
  - id: T1
    summary: consume with a bounded in-flight buffer that pauses at the limit
    files: [app/consumer.py]
    ambiguity: low
  - id: T2
    summary: apply an event once per event id and only when it moves the state forward
    files: [app/orders.py]
    ambiguity: low
PLAN_EOF
