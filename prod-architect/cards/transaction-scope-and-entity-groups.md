---
id: transaction-scope-and-entity-groups
cite: paper:megastore
evidence: moderate
thresholds: derived
decision: how large the unit of ACID transactions is, and whether cross-entity invariants get one global transaction or per-group transactions plus asynchronous links
tools: db-postgres
related: cross-service-transactions, multi-region-write-topology, interleaved-hierarchical-schema, incremental-processing-with-notifications
---
## When
Preconditions: You can list the entities a business invariant spans, the writes per second per entity, and the number of regions that must serve reads after a region loss. [own: invariants and per-entity write rate decide the group size]
Scale: A group that takes more than a few writes per second sustained is a candidate to split. [own: each group's log is one serial point, so its commit latency caps the rate] Numeric bar: over 5 sustained writes per second per group. [own: five writes a second per group is a leader's practical ceiling]
## Choose
- In a sharded SQL schema, lead each child table's primary key with its root's key so the root and its children share a shard and most transactions stay on one. [cite: paper:f1-distributed-sql]
- Make the transaction unit a partition with natural locality, such as one user's or one tenant's data: full ACID inside the group, a replicated log per group. [cite: paper:megastore]
- Replicate each group's log synchronously across data centers with Paxos so a surviving site can serve it, and accept a write rate per group bounded by the replication round trips. [cite: paper:megastore]
- Join groups with asynchronous queued messages, and treat global secondary indexes as eventually consistent, so a cross-group read can lag. [cite: paper:megastore]
- Pick one global strictly serializable keyspace when cross-entity invariants are common and transactions stay short; the unbundled design pays with conflict aborts and a short transaction lifetime. [cite: paper:foundationdb]
- Choose group keys so the hottest entity is not alone in a group with all its neighbours. [own: a celebrity entity serializes every write of its neighbours]
- On one node, keep a single database and add the group notion as a key prefix. [own: it keeps the later split cheap without paying replication now] [tools: db-postgres]
- Before fixing group boundaries, write down each invariant with the updates that must commit together to keep it; an invariant that spans two groups costs two-phase commit or asynchronous messaging between them. [cite: paper:megastore]
- When cross-row transactions are needed on a store that is atomic only per row, a client-driven two-phase commit with a primary lock and a central timestamp source gives snapshot isolation; budget the extra lock writes and the locks a crashed client leaves behind, which a later reader must find and roll forward or back. [cite: paper:large-scale-incremental-processing]
## Avoid
- Modelling a whole large tenant as one group when its writes exceed one log's rate. [own: one log gives one write order and caps throughput]
- Assuming a cross-group invariant holds at read time because each group is consistent. [cite: paper:megastore]
- Long interactive transactions on the global keyspace store. [cite: paper:foundationdb]
## Trade-offs
Small groups give throughput and cheap failover and push invariants into application code. A global transaction removes that code and adds abort retries under contention.

Reversal trigger: Split an entity group when it exceeds about 5 sustained writes per second or its lock wait passes 100 ms; merge groups when over 20% of operations span two. [own: five writes per second per group is a single-leader ceiling]

## Failure modes
- Group log becomes the bottleneck. Detect with per-group commit latency and queue depth.
- Cross-group message backlog. Detect with oldest unprocessed queue message age.
- Abort storm on a global store. Detect with conflict rate per transaction type.
## Alternatives
- Single-node ACID on db-postgres: wins while one node carries the write rate.
- Saga across services, see cross-service-transactions, with db-postgres per service.
- Globally replicated transactional store: none in tree.
