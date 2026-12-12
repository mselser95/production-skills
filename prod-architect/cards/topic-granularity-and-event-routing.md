---
id: topic-granularity-and-event-routing
cite: paper:kafka
evidence: moderate
thresholds: derived
decision: whether events travel on one topic per event type, one stream per entity carrying several types, or one shared stream routed by subject
tools: broker-kafka, broker-nats
related: log-vs-queue-messaging, stream-partition-key-and-ordering-scope, encoding-and-schema-evolution, log-retention-and-compaction-choice
---
## When
Preconditions: More than one event type is published about the same business entity, consumers subscribe to different subsets, and you know which consumers need events of one entity in order. [own: ordering needs decide the grouping]
Scale: More than 5 event types or 3 independent consumer teams; below that one stream per service is enough. [own: routing cost grows with types times consumers]
## Choose
- Group by ordering need first, using the key rules of stream-partition-key-and-ordering-scope: events that a consumer must see in the order they happened for one entity share one topic and one key, because order is kept only inside a partition. [cite: paper:kafka]
- Put several event types in one entity topic when consumers need their relative order (created, paid, shipped), and carry a type field plus a schema version in the envelope. [own: separate topics give no order between types]
- Use a topic per type when the types have very different volume, retention or access rules, so a high-volume type does not set cost for a rare one. [own: retention and ACLs apply per topic]
- On a subject-routed broker, build a dotted hierarchy (domain.entity.event) and bind consumers with filters on the exact subject they handle. [own: filtering on the server saves delivering and discarding on the client] [tools: broker-nats]
- Create topics only through a reviewed declaration with a stated owner, partition count and retention; leave auto-creation off. [own: a typo in a producer otherwise creates a silent new topic] [tools: broker-kafka]
- Publish a contract per topic (schema, owner, compatibility mode), see encoding-and-schema-evolution, so adding a type is a registered change. [own: consumers on a mixed topic must ignore unknown types]
## Avoid
- A topic per tenant or per entity instance; metadata and file handles grow with the count. [own: the partition total is topics times partitions]
- One catch-all topic where every consumer filters client-side. [own: each consumer reads all bytes to use a few]
- Splitting one entity's lifecycle across topics and then joining them back to recover order. [own: the join reimplements what one partition gives free]
## Trade-offs
Fewer, wider topics keep order and simplify consumers but force them to skip types they do not want and couple retention across types. Narrow topics isolate cost and access and push ordering and joins onto consumers.

Reversal trigger: Split a topic when its consumers each discard over 70% of messages; merge topics when over 100 topics each carry under 1 message per second. [own: 70 percent discarded means consumers pay to filter]

## Failure modes
- Consumer crashes on an unknown type after a producer adds one. Detect with the deserialization error rate per consumer after each producer deploy.
- Topic sprawl. Detect with topic count and partition total per cluster against the declared list.
- Lag on a wide topic caused by a type the consumer ignores. Detect with consumed versus processed message rate per consumer.
## Alternatives
- Partitioned log topics, built with broker-kafka.
- Subject hierarchy over a stream with filtered durable consumers, built with broker-nats.
- Queue per consumer fed by fan-out, built with broker-sqs; each consumer sees its own copy, order only with FIFO.
