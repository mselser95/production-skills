---
id: consumer-fetch-batching-and-inflight-cap
cite: paper:kafka
evidence: moderate
thresholds: derived
decision: how many messages a consumer pulls per request and may hold unacknowledged, and whether acknowledgement is per message or per batch
tools: broker-nats, broker-sqs
related: consumer-group-timeouts-and-rebalance-policy, backpressure-and-overload, poison-message-and-dead-letter-policy, job-queue-priority-lanes-and-leases, dead-letter-and-poison-message-policy
---
## When
Preconditions: A consumer pulls from the broker, per-message handling cost is known (p50 and p99), and the broker redelivers anything not acknowledged within a deadline. [own: the deadline bounds the batch]
Scale: More than 100 messages per second per consumer, or a handler with a per-call fixed cost (a database round trip) above 5 ms. [own: batching pays when fixed cost dominates]
## Choose
- Let the consumer pull at its own pace instead of having the broker push; a slow consumer then falls behind on disk rather than being flooded. [cite: paper:kafka]
- Pick the batch so that batch size times mean per-message time times the downstream slowdown you must ride out is at most half the ack deadline (deadline 60 s, mean 0.1 s and a 5 times slowdown give at most 60 messages); batch size times p99 is the same rule only when the p99 is 5 times the mean, and a seeded simulation (lognormal, mean 0.1 s, p99 0.5 s) put the largest slowdown a 60-message batch rode out with under 1 percent of batches past the deadline at 6 times, 4 times when the mean was 0.2 s, 8 times at 0.05 s, so name the slowdown instead of reading the p99. [cite: bench:batch-size-redelivery-slowdown] [own: 60 x 0.1 x 5 = 30 s, half the 60 s deadline]
- Cap messages in flight without acknowledgement per consumer or per queue (1000 on the shipped orders-worker), so memory and redelivery after a crash stay bounded. [own: unacked messages return together when the consumer dies] [tools: broker-nats]
- Use long polling on queue brokers (20 s wait in the shipped queues) so an empty queue costs one request per 20 s instead of a tight loop. [own: 20 s waits cut idle requests from many per second to 3 per minute] [tools: broker-sqs]
- Acknowledge per message, or report partial batch failure, so one bad message does not return its 9 successful neighbours to the queue. [own: batch-level failure replays every success]
- Batch the downstream write too (one multi-row insert per batch) with idempotent keys, since that is where the throughput gain lives. [own: the saved round trips are the benefit]
## Avoid
- A prefetch window larger than what can be processed within the ack deadline; the tail expires and is redelivered while still queued locally. [own: waiting time inside the client counts against the deadline]
- Acknowledging before the effect is durable to speed up the loop. [own: a crash then loses the message]
- Unbounded in-flight on a pull consumer; the first slow downstream fills memory. [own: nothing else limits what is held]
## Trade-offs
Bigger batches raise throughput and lower per-message cost but add up to a batch time of latency, widen the redelivery blast radius when a batch fails, and need partial-failure handling. Small batches are simpler and cost more calls.

Reversal trigger: Cut the in-flight cap when redelivery after a crash exceeds 1% of messages, and raise the batch when fetch round trips use over 20% of consumer time. [own: redelivering 1 percent of messages after a crash is the usual duplicate tolerance]

## Failure modes
- Redelivery churn from deadlines shorter than the batch time. Detect with the redelivery counter rising with throughput flat.
- Memory growth in the consumer. Detect with in-flight count against its cap and process memory.
- Idle polling cost. Detect with empty-receive ratio above 90% of receive calls.
## Alternatives
- Pull consumer with explicit ack and a pending cap, built with broker-nats.
- Managed queue with long polling and per-message delete, built with broker-sqs.
- Offset-commit per batch on a partitioned log, see consumer-group-timeouts-and-rebalance-policy, built with broker-kafka.
