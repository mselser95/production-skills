---
id: consistency-model-choice
cite: paper:consistency-tradeoffs-modern-distributed
evidence: moderate
thresholds: derived
decision: which consistency level each operation needs given its latency and availability cost
tools: db-postgres, db-mongo
related: leader-follower-read-consistency, consensus-when-you-need-it, cache-consistency-at-scale, leaderless-quorum-stores, linearizability-scope-and-verification, multi-region-write-topology, partition-behavior-per-operation, serializable-implementation-choice, causal-consistency-across-regions, per-record-mastership-and-migration
---
## When
Preconditions: Each operation has a stated invariant it must preserve, and you know the round-trip time between replicas in milliseconds and whether the operation must survive a partition. [own: invariants and round-trip time are the inputs]
Scale: Cross-region strong consistency adds at least one inter-region round trip per write: about 10 to 30 ms within a continent, 60 to 250 ms between continents. [own: planning figures for round-trip times]
## Choose
- Decide per operation, not per system: name the invariant, then pick the weakest model that preserves it. [own: weakest sufficient model minimizes cost]
- Use linearizable behavior for operations on a single object that need a real-time order, such as a unique claim or a leader pointer. [cite: paper:linearizability]
- Use serializable transactions for multi-object invariants; accept that they need coordination, and know which weaker isolation levels are achievable without it. [cite: paper:highly-available-transactions] [tools: db-postgres]
- Use causal or session-level guarantees where users need to see their own actions in order but not a global order. [cite: paper:highly-available-transactions]
- When a partition happens, a system chooses between answering and being consistent; in normal operation it chooses between latency and consistency, so budget for both. [cite: paper:consistency-tradeoffs-modern-distributed]
- Under overload or failure, degrade by returning partial results rather than failing whole requests where the product allows. [cite: paper:harvest-yield-scalable-tolerant]
- Before paying for linearizability, look for a second channel carrying the same fact (a queue message announcing a stored object): the race between the two channels is the usual hidden need, and passing a version through the second channel, or causal consistency, often meets it without a global order. [cite: ddia1:ch09 §Cross-channel timing dependencies]
- When eventual consistency is acceptable, state the budget as a probability of a fresh read within a stated time after commit and verify it by measurement, not as the bare word eventual. [cite: paper:probabilistically-bounded-staleness]
```yaml
operations:
  unique_claim: linearizable
  transfer: serializable
  feed_read: causal_session
  view_counter: eventual
```
- Decide which party owns each client-centric guarantee (read your writes, monotonic reads, session, causal): when the store itself offers only a weaker level, the application or client library must carry a version token to supply the guarantee, so a weaker store level moves work to every client; prefer a store-side guarantee when many clients or languages would each have to reimplement it. [cite: paper:eventually-consistent-vogels]
## Avoid
- A single global consistency setting for every operation. [own: costs and needs differ per operation]
- Promising both full consistency and availability during a partition. [cite: paper:brewer-s-conjecture-feasibility]
- Assuming eventual consistency is safe for invariants that span objects. [cite: paper:highly-available-transactions]
- Treating every inconsistency alike: a stale read is a timeliness fault that waiting repairs, while a lost, duplicated or contradictory record is an integrity fault that never heals and needs checking and repair; spend coordination on integrity first, and give an invariant strong timeliness only when users act on it immediately. [cite: ddia1:ch12]
## Trade-offs
Reverse when measured p99 latency or partition errors cost more than the anomalies of a weaker model, or the reverse for the stronger one.
Stronger models cost latency and availability and simplify application code; weaker models invert both. The failure case to price is the partition, and the common case to price is the extra round trip.

Reversal trigger: Move an operation to a stronger level when stale reads above 1 s cause a user-visible error more than once per 10000 requests; weaken it when its p99 latency doubles for no such errors. [own: one stale read error per 10000 requests is a visible but rare defect rate]

## Failure modes
- A single primary loses acknowledged writes on failover. It is linearizable only with a synchronous standby; with asynchronous replication, failover drops recent commits. Detect with replication lag at failover and a commit-count check afterwards.
- Anomalies from too weak a model, such as double claims. Detect with invariant audits and a duplicate-claim counter.
- Tail latency from too strong a model. Detect with p99 write latency by region and commit wait time.
- Unavailability during partitions. Detect with the quorum-unreachable error rate and per-region success rate.
## Alternatives
- A relational database with serializable isolation on one primary with a synchronous standby, a PostgreSQL technique (the db-postgres module ships one server and no replication topology).
- A document store with tunable read and write concern per operation, built with db-mongo.
- A globally synchronous database; none in tree.
