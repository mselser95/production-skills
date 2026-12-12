---
id: stream-partition-key-and-ordering-scope
cite: paper:kafka
evidence: moderate
thresholds: derived
decision: which field a stream is partitioned by, which fixes the scope within which events stay ordered and what state a task can hold locally
tools: broker-kafka
related: ordering-and-clocks, hot-key-and-skew-mitigation, topic-granularity-and-event-routing
---
## When
Preconditions: You can list the questions consumers ask of the stream, name for each the smallest group of events whose relative order matters (one account, one order, one device), and know the distribution of events over those groups. [own: the order group is the candidate key]
Scale: If the busiest key carries more than 1 / partitions of the traffic, that partition is the ceiling for the whole topic; with 50 partitions a key above 2 percent of traffic already breaks an even split. [own: 1 / 50 = 2 percent arithmetic]
## Choose
- Partition by the entity whose events must be applied in order, and rely on order only inside that key; across keys there is no order, so no consumer may assume one. [cite: paper:kafka]
- If two consumers need different keys (orders by customer, and by product), publish one topic per key choice, or re-key through a repartition step, rather than bending one key to both. [own: one key cannot serve two grouping needs]
- Put a per-key sequence number in each event so consumers detect gaps and duplicates without trusting the broker. [own: end-to-end check independent of the transport] [tools: broker-kafka]
- Put what must be atomic together in ONE event (an order with its lines); one key gives order, not atomicity, since a producer crash can land the first of two messages without the second, unless you use producer transactions. [own: separate messages can be partially written on a crash]
- Where one key is far hotter than the rest, add a sub-key (key plus a small shard number) and merge downstream, accepting per-sub-key order only. [own: splitting a key gives up order across the sub-keys]
## Avoid
- Random or round-robin keys on a stream whose consumers keep state per entity. [own: any task then needs the state of every entity]
- Time or a low-cardinality field (country, status) as the key. [own: few distinct values give few active partitions]
- Changing the key function in place on a live topic. [own: old and new events for one entity land on different partitions]
## Trade-offs
A fine key balances load and limits order to one entity; a coarse key gives wider order and skew. Re-keying costs a second topic and latency.

Reversal trigger: Re-key when the busiest partition exceeds 3 times the mean throughput for an hour or ordering is needed across more than 1 key. [own: three times the mean saturates one task first]

## Failure modes
- Out-of-order effects for one entity. Detect with a per-key sequence gap or reorder counter.
- Hot partition. Detect with the ratio of top partition rate to median above 3.
- Consumer state missing keys after a repartition. Detect with key-not-found count in the stateful task.
## Alternatives
- Subject hierarchy routing, in broker-nats.
- No ordering needed: competing consumers, in broker-sqs.
- Database row as the serialiser per entity, in db-postgres.
