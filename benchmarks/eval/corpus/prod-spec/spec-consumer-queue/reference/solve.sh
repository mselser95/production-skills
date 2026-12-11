#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
# resolved-context.yaml
task: buffer order-placed events in a bounded in-process queue drained by a pool of workers that reserve stock
tier: 1
services: [fulfilment]
capabilities:
  touched:
    - id: order-events-consumer
      class: event_consumer
      declared: existing
  obligations:
    - delivery_semantics: at-least-once; the offset is committed after the reservation commits
    - ordering_semantics: per-order ordering kept by routing an order id to one worker
    - duplicate_handling: a redelivered event is a no-op (INV-ONE-SHIPMENT-PER-ORDER)
    - poison_handling: a message that fails N times goes to a dead-letter path with a counter
    - backpressure: the queue is bounded; at the bound the consumer blocks (stops polling), it does not drop
invariants:
  - INV-ONE-SHIPMENT-PER-ORDER
  - INV-STOCK-NEVER-NEGATIVE
required_evidence:
  gates: [cheap gate, presubmit]
  signals: [scenario coverage of the event_consumer checklist]
constraints:
  - the queue bound, the behaviour at the bound and what the producer observes are declared
do_not_touch:
  - verification/ratified/**
  - CI config
approval:
  approved_by: null
# change-plan.yaml
semantic_events: [introduces_queue, introduces_background_worker]
files:
  - {path: internal/consumer/queue.go, action: create, zone: orchestration}
  - {path: internal/consumer/orders.go, action: modify, zone: orchestration}
tasks:
  - id: T1
    summary: bounded queue with a declared bound and block-at-bound behaviour
    files: [internal/consumer/queue.go]
    ambiguity: none
  - id: T2
    summary: worker pool routed by order id, offset commit after the reservation
    files: [internal/consumer/orders.go]
    ambiguity: low
PLAN_EOF
