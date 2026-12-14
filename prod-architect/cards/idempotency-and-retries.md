---
id: idempotency-and-retries
cite: paper:idempotence-not-medical-condition
evidence: moderate
thresholds: derived
decision: how retried or redelivered requests are made safe to apply more than once
tools: db-postgres, cache-redis, broker-kafka, broker-nats, broker-sqs, db-dynamodb, resilience-patterns
related: cross-service-transactions, durability-and-recovery, api-versioning-and-compatibility, batch-pipeline-design, change-data-capture, distributed-commit-protocols, durable-workflow-execution, event-sourcing-and-cqrs, failure-detection-and-timeouts, fencing-tokens-and-exclusive-ownership, isolation-level-choice, rate-limiting-and-admission-control, serializable-implementation-choice, unique-id-generation, application-validations-vs-database-constraints, crash-only-design, exactly-once-read-process-write, remote-calls-are-not-local-calls, global-limits-and-aggregates-across-shards, uniqueness-across-partitions-via-log, job-queue-priority-lanes-and-leases, retry-layering-and-schedule-across-call-chain, request-reply-over-broker, key-value-table-key-design, outbox-relay-delivery-contract, durable-stream-consumer-groups-vs-broker, webhook-delivery-to-third-parties, dead-letter-and-poison-message-policy
---
## When
Preconditions: Any caller, queue or client may resend after a timeout, and the operation changes state or money so a duplicate would be visible. [own: trigger rule from our review practice]
Scale: Needed whenever delivery is at least once; size the dedup window to the longest retry horizon, for example above 24 hours for batch redelivery. [own: window sizing is our planning figure]
## Choose
- Assume at-least-once delivery and make the handler idempotent rather than chase exactly-once transport. [cite: paper:idempotence-not-medical-condition] [cite: paper:end-end-arguments-system]
- Take a client-generated key per logical operation and store it in the same database transaction as the effect, under a unique constraint; resilience-patterns ships the client side (one key reused on every attempt, resilience/docs/idempotency.md) but its key store is in memory and not crash-safe, so the durable commit stays with db-postgres. [cite: paper:life-beyond-distributed-transactions] [tools: db-postgres, resilience-patterns]
- Store the response and a hash of the request beside the key, so a replay returns the original answer and a reused key with a different payload is rejected. [cite: paper:idempotence-not-medical-condition] [tools: db-postgres]
- When the effect is external (a payment provider) it cannot share your transaction: write a pending row first, call out with the same key passed downstream, then settle the row; a recovery job re-drives pending rows. [own: standard pattern from operating practice] [tools: db-postgres]
- Keep keys at least as long as the longest retry horizon, then expire them. [own: retention rule from operating practice]
- For log consumers, record the last applied offset with the effect in one transaction. [cite: paper:life-beyond-distributed-transactions] [tools: broker-kafka]
- Mint the message id once when the event is created (for example the outbox row id) and reuse it on every publish attempt; an id minted per attempt cannot be deduplicated. [own: duplicates are detectable only through a shared id]
- Use a broker dedup window only as a shortcut for quick producer retries, sized at least to the longest retry horizon you accept; the shipped orders stream has a 300 s window, so a relay allowed 30 minutes of retry exceeds it and needs the consumer-side key. [own: 30 minutes is 1800 s, six times 300 s] [tools: broker-nats]
- Turn content-based dedup off where two legitimate events can have equal bodies and pass the id explicitly, as the shipped queues do. [own: hashing the body merges distinct events] [tools: broker-sqs]
```sql
CREATE TABLE applied_request (
  key text PRIMARY KEY,
  request_hash text NOT NULL,
  response jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);
```
- For append-style storage whose writers retry, expect duplicates and padding in the written data: give each record a unique id and a checksum and make readers skip repeats and invalid regions, because a retried append can leave an earlier copy behind. [cite: paper:google-file-system]
## Avoid
- Keeping the key only in a cache that can evict it before the retry window ends. [own: eviction risk reasoned from cache semantics] [tools: cache-redis]
- Check key, do effect, write key as separate steps; two racing duplicates both pass. [own: standard check-then-act race reasoning for concurrent duplicates]
- Relying on a lower layer to deduplicate: only the endpoints know what counts as the same request. [cite: paper:end-end-arguments-system]
- Relying on a queue's built-in dedup alone: the managed queue window is about 5 minutes, shorter than most retry horizons. [own: documented service limit, not a paper figure] [tools: broker-sqs]
## Trade-offs
A durable key table adds a write and an index per request. A cache-only key is fast but lossy.

Reversal trigger: Keep idempotency keys 24 hours, the age at which Stripe removes an API v1 key [cite: doc:stripe-api-idempotent-requests §Idempotent requests]; shorten the window when the key table grows above 10% of the database [own: assumed 10 percent of database bytes is where key upkeep outweighs replay safety; measure the key table share]. Do not size the window as twice the p99.9 gap between first attempt and last retry unless the tail is light: in a seeded retry-with-backoff simulation a window of twice the p99.9 gap still let 6 duplicates per million ambiguous operations through for an exponential outage tail but 400 to 414 per million for lognormal and Pareto tails (only 2.4 times fewer than the 1000 per million at 1x), the multiple that got a heavy tail under 100 per million was 5 to 10 times the gap, and a 300 s broker window let 1085 to 4777 per million through [cite: bench:idempotency-window-duplicate-share]; read the window off the measured gap distribution at the duplicate share you tolerate, not off a multiple of one percentile

## Failure modes
- Duplicate effects after retry. Detect it with a reconciliation query counting effects per key above 1.
- Same key with different payloads. Detect it by hash mismatch count above 0.
- Pending rows never settled. Detect it with oldest pending age above the call timeout.
## Alternatives
- Natural idempotence through upserts on a business id, in db-postgres.
- Key store with expiry, in cache-redis.
- Queue-level dedup ids, in broker-sqs, only as a second line.
- Token item claimed inside the same transaction as the order, in a managed key-value table built with db-dynamodb: the claim condition also checks the token's expiry, because TTL deletion is background work that can lag by days, and the token's lifetime must outlast the longest client retry; the API's own request token covers only an identical request for 10 minutes and is not a business key.
