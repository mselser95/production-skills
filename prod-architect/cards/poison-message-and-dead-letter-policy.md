---
id: poison-message-and-dead-letter-policy
cite: paper:queues-databases
evidence: moderate
thresholds: derived
decision: what a consumer does with a message it cannot process (retry, delay, park aside, or halt) so one bad message neither loops forever nor blocks everything behind it
tools: broker-sqs, broker-kafka, broker-rabbitmq, db-postgres
related: log-vs-queue-messaging, queue-in-the-database, job-queue-priority-lanes-and-leases, retry-layering-and-schedule-across-call-chain, delayed-and-scheduled-delivery, consumer-fetch-batching-and-inflight-cap
---
## When
Preconditions: A consumer reads from a queue or log, a handler can fail for causes you can split into transient (dependency down) and permanent (bad payload, violated rule), and you know whether order within a key matters. [own: the split and the order rule pick the policy]
Scale: With a retry delay of 30 seconds and 10 attempts a message occupies a worker for about 5 minutes if the delay is an in-process sleep (a broker-side delay frees the worker) before it is parked; at 100 such messages a minute that is 500 worker-minutes a minute of wasted capacity. [own: 10 x 30 s x 100 per minute arithmetic]
## Choose
- Classify failures in the handler: retry transient ones with exponential backoff and jitter, and send permanent ones to a dead-letter destination at once, with the original payload, error and attempt count. [own: retrying a permanent failure never succeeds] [tools: broker-sqs]
- On a work queue (order does not matter) cap attempts (for example 5 to 10) and then park; the queue keeps flowing while parked messages wait for a human or a fix. [own: a capped retry stops one message consuming workers forever] [tools: broker-sqs]
- On a keyed log where order per key matters, parking one message lets later ones for that key overtake it; choose per topic between halting that partition (alert, fix, resume; the queues-as-databases paper likewise treats a queue whose servers keep failing as broken and needing a human) [cite: paper:queues-databases]; or parking with a per-key block that holds later messages for the same key. [own: skipping breaks the per-key sequence]  [tools: broker-kafka]
- Treat the dead-letter store as a queue with an owner, an age alert, and a redrive tool that replays through the normal handler once the cause is fixed. [own: an unowned parking lot is a silent data loss] [tools: db-postgres]
- Make the handler idempotent so redrive and redelivery are safe. [cite: paper:end-end-arguments-system]
- Where the broker supports it, set the attempt cap on the queue itself (a finite delivery limit and a dead-letter exchange) so the broker parks the message after the last redelivery, and let only an operator role read the dead-letter queue. [own: a cap in the broker holds for every consumer, including a buggy one] [tools: broker-rabbitmq]
## Avoid
- Infinite immediate retry; it burns a worker and hides the failure. [own: no backoff turns one message into a hot loop]
- Dropping a failed message after the last attempt with only a log line. [own: the data is gone and nobody is paged]
- One shared dead-letter destination for every consumer with no tag of the origin. [own: redrive cannot tell which handler to run]
## Trade-offs
Halting a partition protects order and stops the pipeline for every key on it; parking keeps the flow and needs a policy for ordering. Backoff lowers load on a struggling dependency and raises the time to deliver.

Reversal trigger: Halt a partition instead of parking when over 1% of messages are parked in 5 minutes, since the cause is probably systemic; retry up to 5 attempts first. [own: one percent parked in five minutes shows a systemic cause]

## Failure modes
- Dead-letter depth growing. Detect with depth and oldest age, alert when oldest age exceeds a day.
- Redrive loops straight back to the dead letter. Detect with the redrive success ratio.
- Consumer lag from one stuck partition. Detect with lag per partition, not only the total.
## Alternatives
- Native redrive and dead-letter queues, in broker-sqs.
- Retry-topic and parking-topic pattern, in broker-kafka.
- Failed rows in a table with a status column, in db-postgres; see queue-in-the-database.
- Delivery limit and dead-letter exchange configured as code, in broker-rabbitmq.
