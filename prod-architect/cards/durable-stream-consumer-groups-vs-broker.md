---
id: durable-stream-consumer-groups-vs-broker
cite: paper:queues-databases
evidence: moderate
thresholds: derived
decision: whether a durable work queue is a stream with consumer groups on the cache engine (a separate persistent instance), a queue table, or a broker, and what a crash loses on each
tools: cache-redis, broker-kafka, broker-sqs, broker-rabbitmq
related: log-vs-queue-messaging, queue-in-the-database, queue-delay-target-and-drop-policy, idempotency-and-retries
---
## When
Preconditions: You know the sustained enqueue rate, the largest backlog you must hold in memory, how many acknowledged writes a host crash may lose, whether handlers are idempotent, and who already operates a broker. [own: a stream holds its backlog in memory, so the backlog bound is a memory bound]
Scale: The persistent instance loses up to about 1 s of acknowledged writes on a host crash with the shipped per-second fsync, about 2 s if an fsync stalls, and none with fsync on every write; a process kill loses none. [own: documented behaviour quoted by the module, a host crash is not simulated there]
## Choose
- Use a stream with consumer groups when a cache engine is already run, the backlog fits in memory, the work is at-least-once with idempotent handlers, and a broker would be a new system to operate; run it as its own instance with no eviction and persistence on, never inside the cache. [own: a queue on an evicting cache loses work silently]
- Make every handler idempotent on the entry's own key and acknowledge after the effect; an ownership re-check and the acknowledgement are two commands, so a claim between them runs a handler twice. [own: at-least-once delivery repeats work by design]
- Trim by the smallest of the last-delivered id and the oldest pending id across all groups, never by a blind length cap, which deleted 7 delivered-but-unacknowledged entries in the module's control run. [own: measured by the module's live lane on its pinned image]
- Pick the broker over the stream when the backlog exceeds memory, when replay for many readers is the need, or when a managed service removes the operation: broker-sqs for competing consumers, broker-kafka for a replayable log, broker-rabbitmq for routing with a delivery limit. [own: a stream's replay and capacity are bounded by one instance's memory]
- Pick a queue table when the work commits with business data in one database and the rate is low, see queue-in-the-database. [cite: paper:queues-databases]
## Avoid
- Treating the stream as exactly-once: a dead letter can be written twice after a crash between its append and the acknowledgement of the original, so the reader dedupes. [own: the module states no exactly-once]
- Counting on replication for durability: it is asynchronous, so an acknowledged write that never reached the replica is lost on failover, and waiting for replicas narrows that window without closing it. [own: the module documents this and did not run replication]
## Trade-offs
A stream is the cheapest durable queue where a cache engine already runs, and it ties queue capacity to one instance's memory, so one stuck entry holds back trimming and so memory (delivery of other entries continues) and a full instance refuses producers instead of dropping work. A broker costs a system to run and removes the memory bound. Reverse to a broker when the backlog age or size approaches the memory limit; the module sets no such ratio, so any percentage you pick (for example half of the limit) is a convention of yours, not a measured figure.

Reversal trigger: Move to a broker when the stream exceeds 50% of the cache engine's memory or a crash loses more than 1 second of acknowledged messages. [own: half the memory is where the cache engine cannot also hold its cache role]

## Failure modes
- One stuck entry holds back trimming, so memory grows: detect with the pending-stuck alert (pending count flat and deliveries flat) and page on it.
- Work deleted by an operator or a blind trim: detect with the entries-lost invariant (stream length below undelivered plus pending).
- A janitor that died: detect with its up series and its last-sweep timestamp going stale.
- Not proven by the module: a host crash or power loss, replication and failover, and an alert delivered end to end were not run; the ACL cannot stop a producer from trimming the queue, and one instance means no cluster key rules.
## Alternatives
- Stream on the cache engine's persistent overlay, built with cache-redis (the `redis/streams` directory, its own compose file, ACL file and volume): wins for a small idempotent work queue next to an existing cache.
- Queue table, built with db-postgres: wins when the job must commit with the business change.
- Managed queue, built with broker-sqs: wins for simple competing consumers with managed operations.
- Replayable log, built with broker-kafka: wins for many readers and replay; broker-rabbitmq wins for routing and a broker-enforced delivery limit.
