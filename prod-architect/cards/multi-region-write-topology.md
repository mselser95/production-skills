---
id: multi-region-write-topology
cite: paper:spanner
evidence: moderate
thresholds: derived
decision: how writes are accepted across regions: one home region per record, multi-leader with merge, or a globally consensus-replicated store
tools: none
related: conflict-resolution-multi-writer, consistency-model-choice, partitioning-and-rebalancing, consensus-when-you-need-it, ordering-and-clocks, partition-behavior-per-operation, storage-layers-and-geo-replication, transaction-scope-and-entity-groups, causal-consistency-across-regions, multi-leader-replication-topology, leaderless-vs-leader-consensus-multi-region, per-record-mastership-and-migration, disaster-recovery-and-backup-policy
---
## When
Preconditions: Users or data sit in at least two regions, you have measured the round trip time (RTT) between each pair, and you know which records tolerate conflicts. [own: RTT sets the latency of every cross-region option]
Scale: A write to a remote home region costs about RTT plus local work, and a consensus write costs at least the RTT to a majority of regions; compare both with the write latency budget. [own: lower bounds from message round trips] Numeric bar: round trip between regions of 100 ms or more. [own: roughly 100 ms is the round trip across continents]
## Choose
- When every region must accept writes and the complaints are about order (a reply shown before its post), track explicit dependencies per write and reveal a write remotely only after its dependencies, which keeps writes local. [cite: paper:cops]
- Prefer a home region per record or tenant: writes go to the home, other regions hold read replicas, and no conflicts can arise because one place orders all writes for that key. [own: a single writer per key orders its writes]
- Use globally consensus-replicated writes only when an invariant spans regions, and accept a commit latency of at least one cross-region round trip. [cite: paper:spanner]
- Use multi-leader only for data with a merge rule. The chance two writes to one key conflict is about write rate per key x replication delay, so use it where that product stays far below 1. [own: two writes conflict if they fall inside each other's replication delay]
- For the merge itself use version vectors or per-field merge, and follow ordering-and-clocks: do not compare timestamps from different machines to pick a winner. Last-writer-wins drops one of two concurrent writes whatever the clock skew; skew additionally lets an older write beat a newer one. Use it only where losing a concurrent write is acceptable. [own: a merge rule must be chosen knowing last-writer-wins discards one of two concurrent writes]
- Route a user to the home region of their data by tenant key. [own: this avoids a cross-region hop on every request]
- Drill the region failover regularly and record the measured recovery time and the lost range. [own: untested failover has unknown duration and loss]
- Replicate reference data to every region and read it locally. [own: read-mostly data costs nothing at write time]
- Where each record has a dominant writing region, master the record there and migrate the master when its writers move; a measured one-week trace of millions of user records showed most writes to a record came from one datacenter. [cite: paper:pnuts]
- For a log that must be consensus-replicated across regions, a leaderless protocol lets the replica nearest the client commit non-interfering commands in one round trip, avoiding the far-leader penalty. [cite: paper:epaxos]
## Avoid
- Multi-leader on data with uniqueness or balance constraints. [own: two regions can each accept a violating write]
- Assuming cross-region links never partition. [own: long-distance links do fail and lag]
## Trade-offs
Home-region is simplest and cheapest but remote users pay the RTT; consensus gives uniform semantics at constant RTT cost; multi-leader gives local latency and merge complexity. Reverse from multi-leader when measured conflicts show the merge rule losing user intent.

Reversal trigger: Move from a home-region design to consensus writes when over 20% of writes come from non-home regions and a cross-region round trip under 150 ms is acceptable. [own: a fifth of writes crossing regions at 150 ms adds 30 ms to mean write latency (0.2 x 150); weight your measured inter-region round trips by the real write-origin mix]

## Failure modes
- Conflicts silently overwrite. Detect with a conflict counter and a sampled audit of merged records.
- Regional isolation causes divergence. Detect with replication lag per region pair against your tolerance.
- Failover with an unreplicated tail. Detect with the last applied position per region compared at failover.
## Alternatives
- Single region with replicas, built with db-postgres; the module configures one server and its metrics, no cross-region topology.
- Document store replica set in one region, built with db-mongo; a replica set has one primary, so it is not a multi-leader option.
- Multi-leader or distributed SQL: none in tree.
