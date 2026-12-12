---
id: linearizability-scope-and-verification
cite: paper:linearizability
evidence: strong
thresholds: derived
decision: which operations in a system must be linearizable, how to state that precisely, and how to check an implementation against it
tools: db-postgres
related: consistency-model-choice, consensus-when-you-need-it, isolation-verification-by-history-checking, read-from-any-chain-replica
---
## When
Preconditions: You can name the objects whose operations must appear in one real-time order (a lock, a counter, a uniqueness key), and for each the longest stale read tolerated in seconds. [own: staleness budget picks the object set]
Scale: Applies per object, so cost scales with the number of objects needing it, not data volume; above a few thousand unbatched writes per second per object a single order is the limit. [own: assuming one quorum round trip per write, about 1 ms to 100 ms, and no batching] Numeric bar: above 1000 unbatched writes per second per object. [own: one thousand writes a second is a single register's comfortable rate]
## Choose
- For multi-key transactional guarantees, record histories whose values reveal version order (list appends) and search the dependency graph for cycles; each cycle names the anomaly. [cite: paper:elle]
- State the requirement per object: every operation takes effect at one instant between its call and its return, and the order respects real time. [cite: paper:linearizability]
- Rely on locality: a system is linearizable if each object is, so you may implement and verify objects one at a time. [cite: paper:linearizability]
- Spend linearizable operations on leases, unique constraints and leader pointers; keep the rest on cheaper levels. [own: each such operation pays a quorum round trip]
- Know the price in a partition: the strongest forms need coordination, so a side without a quorum must refuse or wait; plan the user-visible behaviour then. [cite: paper:highly-available-transactions]
- For replicated reads, serve locally only when a replica is known current and else go through the log; the geo-replicated store did this with a per-site coordinator. [cite: paper:megastore]
- Verify with recorded histories: log call and return times per operation, and search for an ordering consistent with a sequential model of the object. [own: the check mirrors the definition of the property]
- A store fed by an ordered log gives linearizable writes but stale reads from copies applied late; make a read linearizable by appending a marker and reading when it returns, by waiting for the log's latest position, or by reading a synchronously updated replica. [cite: ddia1:ch09 §Implementing linearizable storage using total order broadcast]
## Avoid
- Calling a system linearizable because transactions are serializable; serializability has no real-time order. [own: the two conditions constrain different things]
- Taking timestamps from unsynchronised clocks as the order of operations. [own: skew between hosts can invert two operations that did not overlap]
## Trade-offs
A single order costs a round trip to a quorum and a ceiling on per-object write rate. Weaker reads are faster and may return stale data.

Reversal trigger: Narrow linearizability to the objects that need it when over 1000 unbatched writes per second per object are required; verify with a history checker before each release. [own: 1000 writes per second per object is a typical single-writer ceiling]

## Failure modes
- History checker finds a stale read after failover. Detect with a nightly fault-injection run.
- Quorum loss blocks writes. Detect with write error rate by region.
- Coordinator wrongly marks a replica current. Detect with read-your-write violation probes.
## Alternatives
- Single primary with synchronous replica, a PostgreSQL technique (the db-postgres module ships one server and no replication topology): wins for one object set at one site.
- Consensus store: none in tree.
