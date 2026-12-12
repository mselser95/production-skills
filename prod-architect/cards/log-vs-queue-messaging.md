---
id: log-vs-queue-messaging
cite: paper:kafka
evidence: moderate
thresholds: derived
decision: partitioned log versus work queue versus subject-routed pub/sub for a message path
tools: broker-kafka, broker-nats, broker-pulsar, broker-rabbitmq, broker-sqs, cache-redis
related: queue-in-the-database, stream-processing-semantics, backpressure-and-overload, change-data-capture, change-stream-bootstrap-and-catch-up, stream-joins-and-state, transport-and-rpc-choice, poison-message-and-dead-letter-policy, log-retention-and-compaction-choice, consumer-parallelism-and-partition-count, topic-granularity-and-event-routing, durable-stream-consumer-groups-vs-broker
---
## When
Preconditions: You know whether consumers need replay of history, ordering per key, fan-out to several independent consumers, and the retention window in days. [own: these four properties decide the broker class]
Scale: Decide by replay and fan-out needs, not by rate; a log also fits above about 10000 messages per second when several groups read it. [own: planning heuristic, tune per workload]
## Choose
- Pick a partitioned log when several independent consumer groups read the same stream, history must be replayable, and order matters per key; partition by the key that needs order. [cite: paper:kafka] [tools: broker-kafka, broker-pulsar]
- Pick a managed work queue when each message is one job for exactly one worker, replay is not needed, and per-message acknowledgement and redelivery are what you want. [own: queue semantics fit competing consumers] [tools: broker-sqs]
- Pick subject-routed pub/sub when you need low-latency fan-out with wildcard routing and can lose a message: core subjects are at-most-once and never redeliver, so add persistence only where needed. [own: lightweight routing trades durability for latency] [tools: broker-nats]
- Make consumers idempotent regardless of the broker, because redelivery happens in queues and logs. [cite: paper:idempotence-not-medical-condition] [tools: broker-kafka, broker-sqs]
- Size partitions by the consumer parallelism you need, since one partition is read by one consumer in a group. [cite: paper:kafka] [tools: broker-kafka]
- Pick a routed work queue when each message is one job for one worker and you also need routing by key, a finite redelivery limit and a dead-letter queue run by the broker; use a replicated (quorum) queue and publisher confirms so an acknowledged message survives a broker restart. [own: per-message ack and routing without partitions; the module ships and drills the quorum queue, delivery limit and dead-letter queue] [tools: broker-rabbitmq]
```yaml
topic:
  partitions: 12
  retention_days: 7
  key: account_id
consumer_group:
  commit: after_processing
```
- Join the stages of a multi-stage stream pipeline through durable log topics and not through direct calls: a stage that falls behind then accumulates unread messages on the log instead of pushing pressure back onto its producers, and a restarted stage resumes from its stored position. Keep a direct call where a stage must answer inside the original request, which a log hop cannot. [cite: paper:samza-stateful-stream-processing]
## Avoid
- Assuming total order across partitions; order holds only within one. [cite: paper:kafka]
- A log for a plain job queue with a handful of messages per minute, where the operational cost buys nothing. [own: cost outweighs benefit at that volume]
- Hot partition keys that pin most traffic to one consumer. [own: key skew caps consumer parallelism]
- Competing consumers on one work queue where messages depend on each other: redelivery of an unacknowledged message to another consumer reorders processing even if the broker keeps order, so give dependent messages one reader (one partition, or one queue per consumer). [cite: ddia1:ch11]
## Trade-offs
Reverse to a table queue when volume is small and the job must commit with business data. [own: fewer moving parts]
A log gives replay and fan-out but you manage partitions, offsets and rebalancing. A queue hides that but gives no history. Pub/sub is simplest but weakest on delivery guarantees.

Reversal trigger: Use a queue when consumers need per-message acknowledgement and fewer than 2 independent readers replay the data; use a log when 2 or more read the same stream. [own: each extra independent reader of a queue needs its own copy, so two readers double the stored bytes; count independent consumers and their replay needs per topic]

## Failure modes
- Consumer lag grows without bound. Detect with lag per partition alerting above the freshness budget.
- Rebalance storms stop processing. Detect with rebalance count per hour.
- Poison message blocks a partition or cycles in a queue. Detect with redelivery count and a dead-letter depth alert.
- Skewed key overloads one partition. Detect with per-partition throughput variance.
## Alternatives
- Table-as-queue in db-postgres: wins at low volume where the job must commit with business data.
- Log, built with broker-kafka: wins for replay and many consumers.
- Work queue, built with broker-sqs: wins for simple competing consumers with managed operations.
- Subject routing, built with broker-nats: wins for request-reply and low-latency fan-out.
- Routed work queue with a dead-letter exchange, built with broker-rabbitmq: wins for per-message ack, routing and a broker-enforced delivery limit without managing partitions.
- Durable consumer-group stream on its own persistent instance, built with cache-redis (`redis/streams`): wins as a small at-least-once work queue beside an existing cache; loses when the backlog exceeds memory or many readers need replay; see durable-stream-consumer-groups-vs-broker.
