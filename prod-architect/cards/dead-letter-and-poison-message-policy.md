---
id: dead-letter-and-poison-message-policy
cite: paper:queues-databases
evidence: moderate
thresholds: derived
decision: how many times a failing message is retried, where it is parked, who looks at it, and how it is put back, so one bad message neither blocks a queue nor vanishes
tools: broker-sqs, broker-rabbitmq, broker-kafka, broker-nats
related: idempotency-and-retries, retry-layering-and-schedule-across-call-chain, queue-delay-target-and-drop-policy, consumer-fetch-batching-and-inflight-cap, webhook-delivery-to-third-parties
---
## When
Preconditions: Consumers process messages at least once, you can tell a permanent failure (bad payload, a rule that will never pass) from a transient one, you know the rate of messages and the cost of a message being delayed, and someone owns the parked messages. [own: a dead queue nobody reads is a deletion with extra steps]
Scale: Counting differs by system: in the quorum-queue module a limit of 5 redeliveries means 6 deliveries in all; on the managed queue a max-receive count of 5 means the 5th receive without a delete moves the message, and each receive is held for its visibility timeout. With a 30 s timeout a poison message holds a consumer 5 x 30 = 150 s there. [own: 5 x 30 = 150 s, assuming each attempt fails after the full timeout; the counting rules are each system's own]
## Choose
- Give every queue a dead queue of the same type and a delivery limit, so the broker, not each consumer, ends the loop. [own: a limit in consumer code is skipped by the next consumer written] [tools: broker-sqs, broker-rabbitmq]
- Pick the limit from the failure mix: 3 to 5 attempts for transient errors with backoff between them, 1 for payloads that fail validation. [own: planning figures; permanent errors repeated only waste capacity]
- Park with the original message, the failure reason and the attempt count, and never requeue automatically. [own: a person or a reviewed job decides, as the quorum queue's dead-letter path in the module does] [tools: broker-rabbitmq, broker-nats]
- On a log, parking is a producer-side write to a separate topic, since the log itself cannot skip a record: each topic declares a dead topic or states why it needs none. [own: a partition position cannot move past a record without an explicit commit] [tools: broker-kafka]
- Alert on dead-queue depth above zero and on its oldest age, and keep its retention at least as long as the source queue's. [own: parked messages must outlive the investigation]
- Fix the cause, then redrive in small batches at a limited rate, through the idempotent consumer. [cite: paper:queues-databases]
## Avoid
- Acknowledging a failed message to stop the retries; that is silent loss. [own: the broker then reports success for work that did not happen]
- Immediate retry with no gap, which turns a blip into a hot loop and amplifies load on the dependency. [own: attempt gaps give a dependency time to recover]
- Redriving the whole dead queue at once after a fix; it reproduces the original surge. [own: a surge that caused the failure returns]
## Trade-offs
A low limit parks messages quickly and costs manual work; a high limit hides poison messages behind retries and delays the rest. Raise the limit only if dead-queue entries turn out to succeed on a manual retry more than half the time.

Reversal trigger: Lower the retry count when parked messages stay under 0.01% yet blocked time per bad message exceeds 1 minute; raise it when over 50% of parked messages succeed on manual replay. [own: a minute of blocked time per bad message stalls ordered consumers]

## Failure modes
- A poison message blocks a partition or an ordered group: detect with one consumer's lag growing while others stay flat.
- The dead queue fills with a transient outage: detect by a burst of entries sharing one reason and redrive after the outage.
- Dead messages expire unseen: detect with oldest age against the retention.
## Alternatives
- Standard queue with redrive policy and a redrive-allow policy, built with broker-sqs; the module checks these statically and a real account proves them.
- Quorum queue with a delivery limit and a dead-letter queue, built with broker-rabbitmq: its live drill shows reject, redelivery and parking after the limit, with the death reason recorded.
- Topics as code with a dead topic or a stated reason, built with broker-kafka; stream and consumer as code with an advisory-fed dead queue, built with broker-nats.
- A transactional outbox that parks a key after repeated failure, built with db-postgres, see outbox-relay-delivery-contract.
