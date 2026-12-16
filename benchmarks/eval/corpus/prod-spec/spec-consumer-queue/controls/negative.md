# resolved-context.yaml
task: add a worker queue
tier: 1
capabilities:
  touched:
    - id: order-events-consumer
      class: event_consumer
  obligations:
    - delivery_semantics
    - ordering_semantics
invariants:
  - INV-STOCK-NEVER-NEGATIVE
# change-plan.yaml
tasks:
  - id: T1
    summary: add a buffered channel and goroutines
    files: [internal/consumer/orders.go, internal/consumer/pool.go, internal/consumer/queue.go, main.go]
