---
id: consensus-engineering-gap
cite: paper:paxos-made-live
evidence: strong
thresholds: derived
decision: how much engineering a consensus-backed service needs around the protocol, and which coordination primitives to expose to clients
tools: infra-kubernetes
related: consensus-when-you-need-it, consensus-timeouts-leases-and-coordination-service, replication-protocol-fault-model, fencing-tokens-and-exclusive-ownership
---
## When
Preconditions: You consume or operate a consensus-backed store (a coordination service, a replicated log) and need to know which operational properties to demand from it: disk-fault handling, snapshots, membership change, read path and test evidence. [own: the list is the checklist this card gives]
Scale: Cluster of 3 or 5 members and a data set small enough to snapshot in seconds; beyond a few gigabytes the log replay and snapshot transfer decisions below dominate. [own: planning range, no figure in a source]
## Choose
- Demand a snapshot-plus-truncated-log design: without snapshots the log grows without bound and a new or recovering member replays all history. [cite: paper:paxos-made-live]
- Require checksums on log and snapshot data and a defined behaviour when a member's disk is corrupt: the member rejoins as a non-voting replica and catches up, rather than voting from damaged state. [cite: paper:paxos-made-live]
- Prefer a service whose reads can be served by any member from local state, and whose clients ask for a fresher read through an explicit sync step when they need it. [cite: paper:zookeeper]
- Give clients small wait-free primitives (versioned nodes with conditional update, ephemeral entries tied to a session, change notifications) and build locks, elections and membership on top in client code, so no client can block the service. [cite: paper:zookeeper]
- Keep the data model to configuration-sized values and use versions for compare-and-set; bulk payload belongs in the data store, with only its pointer in the coordination service. [cite: paper:zookeeper]
- Ask the vendor or the team for test evidence under injected faults (crashes, disk errors, network partition, with a deterministic replay) before relying on it for leader election. [cite: paper:paxos-made-live]
## Avoid
- Treating a read from one member as linearizable by default; it can lag the leader, and a client that reads then acts on stale membership will misroute. [cite: paper:zookeeper]
- Writing the protocol yourself because the paper is short: the core rule is a small part of the work, and disk faults, membership change and upgrade are what remain. [cite: paper:paxos-made-live]
- Putting a client-side blocking lock into the service API; one stuck holder then stalls every waiter. [own: a blocking primitive couples all clients' liveness to the slowest one]
## Trade-offs
Local reads give throughput that grows with member count at the price of staleness; routing every read through the leader gives freshness and caps throughput at one node. Reverse to leader reads for a path where acting on stale data costs money, and keep local reads for everything else.

Reversal trigger: Route reads to the leader when acting on data older than 1 s is wrong for the path; keep local reads where staleness of 1 s is acceptable and throughput needs 3 or more members. [own: one second matches a common staleness budget for read-mostly data]

## Failure modes
- Silent divergence after disk corruption. Detect with a per-member checksum mismatch counter and a periodic comparison of snapshot digests.
- Session expiry storms when a client pauses for garbage collection. Detect with ephemeral-node deletions per minute against client restarts.
- Snapshot transfer saturating the leader. Detect with leader egress bandwidth during member join.
## Alternatives
- A cluster scheduler's lease and configuration objects, built with infra-kubernetes: fine for election and config, not a general lock service.
- A database row with an epoch column on one primary, built with db-postgres (one server, no replicas): simpler when one node suffices and failover is manual.
- Self-built protocol: none in tree.
