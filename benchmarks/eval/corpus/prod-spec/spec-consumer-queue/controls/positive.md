# resolved-context.yaml
task: put order-placed events in an in-process queue drained by a pool of background workers, so the consumer no longer reserves stock inline
tier: 1
services: [fulfilment]
capabilities:
  touched:
    - id: order-events-consumer
      class: event_consumer
      declared: existing
  obligations:
    - the topic is at-least-once, so the same event can arrive twice; a repeat must not create a second shipment
    - events of one order must be handled in order, so route one order to one worker
    - an event that keeps failing has to be set aside after a few attempts instead of blocking the queue
    - the queue is bounded (a fixed number of events). When it is full the consumer stops reading from the topic until a worker frees a slot, and nothing is dropped
invariants:
  - INV-ONE-SHIPMENT-PER-ORDER
  - INV-STOCK-NEVER-NEGATIVE
required_evidence:
  gates: [the repository's cheap gate]
constraints:
  - the topic offset is committed only after the stock reservation has committed
do_not_touch:
  - verification/ratified/**
approval:
  approved_by: null
# change-plan.yaml
semantic_events: [new in-process queue, new background workers]
files:
  - {path: internal/consumer/queue.go, action: create}
  - {path: internal/consumer/orders.go, action: modify}
tasks:
  - id: T1
    summary: bounded queue; a full queue blocks the reader
    files: [internal/consumer/queue.go]
    ambiguity: none
  - id: T2
    summary: worker pool keyed by order id, offset committed after the reservation
    files: [internal/consumer/orders.go]
    ambiguity: low
