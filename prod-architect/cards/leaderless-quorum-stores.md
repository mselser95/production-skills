---
id: leaderless-quorum-stores
cite: paper:dynamo
evidence: moderate
thresholds: derived
decision: whether a leaderless quorum store fits better than a single-leader database
tools: db-cassandra
related: conflict-resolution-multi-writer, consistency-model-choice, partition-behavior-per-operation, read-repair-and-anti-entropy-cadence, multi-leader-replication-topology, coordination-free-lattice-store
---
## When
Preconditions: Writes must stay accepted during node loss or partition, access is by primary key one key at a time, and the business can reconcile concurrent versions of a key. [own: the three conditions are our fitness test]
Scale: Consider it when data spans more than one node group or region and write availability matters more than read freshness. [own: planning guidance, not a sourced figure] Numeric bar: 2 or more node groups or regions. [own: two sites are the minimum where quorum tradeoffs appear]
## Choose
- Pick a single-leader database by default; pick a leaderless store only when write availability through failures outweighs the loss of transactions and joins. [own: default-to-simple is our decision rule] [tools: db-postgres]
- With strict quorums, choose replicas N, read quorum R and write quorum W so that R plus W exceeds N; then every read set overlaps the latest acknowledged write set. [cite: paper:dynamo]
- Know that this overlap is not linearizability: concurrent writes, failed writes and retries can still expose old or mixed values. [own: the paper does not discuss linearizability]
- Know that a sloppy quorum, which writes to stand-in nodes and hands data back later, deliberately breaks the overlap to stay available. [cite: paper:dynamo]
- Track concurrency per key with version metadata; dotted version vectors keep it bounded and avoid false conflicts. [cite: paper:dotted-version-vectors]
- Keep last-write-wins only for data where dropping one of two concurrent writes is harmless, and make writes idempotent. [cite: paper:dynamo] [own: the harmlessness test is our condition]
- Tune consistency per operation, using tunable levels as the wide-column design does. [cite: paper:cassandra]
- Before choosing R=1 and W=1 for latency, estimate how long after a write a read returns the latest value with high probability, from the measured write, acknowledgement, read and response latency distributions of your own cluster. [cite: paper:probabilistically-bounded-staleness]
- Fit R and W to the workload: for a read-heavy store R of 1 with W equal to N makes reads cheap but lets one down replica block writes; for a write-heavy store W of 1 is fast but leaves a single copy until repair and risks losing the acknowledged write, so keep W plus R above N for anything that must read its own writes. [cite: paper:eventually-consistent-vogels]
## Avoid
- Last-write-wins on data both writers may change: clock skew can silently discard the newer write. [own: this consequence is our analysis, not stated in a paper]
- Multi-key invariants such as uniqueness or balances. [own: such invariants need coordination that quorums lack]
- Running repair less often than the tombstone grace period. [own: deleted data returns once a tombstone is collected before repair]
- Assuming a write reported as failed left no trace: replicas that accepted it keep it and nothing rolls it back, so a later read can return it; treat a failed write as unknown and retry it idempotently. [cite: ddia1:ch05]

## Trade-offs
You gain write availability and no failover step, and pay with application-visible conflicts, repair traffic and weaker guarantees than a leader gives. Larger write quorums raise latency to the slowest replica in the set. Reverse when conflicts or stale reads cost more than failover downtime would: move the data to a single leader.

Reversal trigger: Choose a single-leader database when fewer than 3 nodes are needed or over 5% of operations need a conditional write; read-repair lag above 1 hour is a signal to revisit. [own: a twentieth of operations needing conditional writes forces coordination]

## Failure modes
- Divergent replicas after a partition. Detect with the anti-entropy mismatch count and hint backlog age.
- Lost updates under last-write-wins. Detect by logging timestamp deltas of overwritten values and alerting when two writes to a key land within the clock skew bound.
- Sibling versions grow without bound. Detect with a per-key sibling count histogram.
- Deleted data comes back after a tombstone is garbage-collected before repair reached every replica. Detect by comparing the age of the last completed repair with the tombstone grace period.
## Alternatives
- Single-leader relational database with synchronous standby, a PostgreSQL technique (the db-postgres module ships one server and no replication topology).
- Document store with replica sets and majority write concern, built with db-mongo.
- Wide-column store with tunable quorums, built with db-cassandra as a single node for development and CI (the module ships no multi-node topology); it wins when writes must stay available across node loss and the access paths are known in advance, while replication factor, consistency levels and repair stay yours to design.
