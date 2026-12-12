---
id: coordination-free-lattice-store
cite: paper:anna
evidence: moderate
thresholds: derived
decision: whether a key-value tier avoids locks and atomics inside a node and coordination across nodes by making every value a merge-friendly lattice, and what that rules out
tools: db-cassandra, cache-redis
related: crdt-state-vs-operation-and-invariant-limits, leaderless-quorum-stores, hot-key-and-skew-mitigation
---
## When
Preconditions: Values can be modelled as lattices (merge by union, maximum, or a per-writer map of versions), clients tolerate reading a stale or not-yet-merged value, and no operation needs to read-modify-write across keys atomically. [own: cross-key atomicity needs ordering that a lattice merge cannot supply]
Scale: Hot keys with more than 10 concurrent writers on a multi-core node, where lock contention rather than the network limits throughput. [own: assuming a lock serialises writers on that key]
## Choose
- Give each core its own copy of its keys' state with no shared memory writes, and exchange updates between cores by merged messages. [own: no shared writes means no lock acquisition on the hot path]
- Choose the value type per key from a small set of lattices (last-writer-wins, set, causal wrapper) matching the consistency the application needs, instead of one global level. [cite: paper:anna]
- Replicate hot keys to more nodes selectively and keep cold keys on fewer, adjusting from observed access counts. [own: replication factor per key trades read capacity against merge traffic]
- Gossip merged state between replicas on an interval equal to your staleness budget. [own: gossip period bounds how stale a replica can be]
- If a single key needs compare-and-set or a uniqueness rule, send that key through a consensus or lightweight-transaction path. [own: a lattice cannot reject a conflicting concurrent write]
## Avoid
- Choosing this tier for balances, locks or leader election; those need a decision, not a merge. [own: merges accept both sides of a conflict]
- Reading a lattice-merged value as proof the write is durable on a quorum; merge acknowledgement and durability are separate signals. [own: an acknowledged merge may sit on one replica only]
## Trade-offs
Scaling with cores and nodes without waiting on locks buys throughput and elasticity, and costs the loss of single-key atomic updates, of cross-key transactions and of read-your-own-writes unless added by a causal wrapper. Reverse to a quorum or consensus store when any feature needs a conditional write.

Reversal trigger: Drop the lattice store when over 5% of operations need an invariant it cannot express, such as a bound or uniqueness check, and move those keys behind a coordinated store. [own: one operation in twenty needing a bound makes the exception the common case]

## Failure modes
- Divergence that never closes after a partition. Detect with replica digest comparison and merge-lag percentiles.
- Hot key hidden behind averages. Detect with per-key request counts and per-core queue depth.
## Alternatives
- Leaderless quorum store, see leaderless-quorum-stores, built with db-cassandra.
- In-memory single-writer cache with replicas, a Redis technique (the cache-redis module ships no replication or cluster profile), when updates are not mergeable.
