---
id: consensus-when-you-need-it
cite: paper:raft
evidence: strong
thresholds: derived
decision: when a system needs consensus and whether to adopt a coordination service instead of building one
tools: infra-kubernetes, db-postgres
related: ordering-and-clocks, consistency-model-choice, consensus-engineering-gap, consensus-timeouts-leases-and-coordination-service, distributed-commit-protocols, failure-detection-and-timeouts, fencing-tokens-and-exclusive-ownership, leader-failover-and-sync-replication, linearizability-scope-and-verification, multi-region-write-topology, replicated-state-machine-scope, replication-protocol-fault-model, byzantine-vs-crash-fault-tolerance, leaderless-vs-leader-consensus-multi-region
---
## When
Preconditions: You need a single agreed value across nodes, such as one leader, one lock holder, one configuration version or one membership list, and a wrong answer costs data or money. [own: this is our test for needing agreement]
Scale: A cluster of 2f+1 members tolerates f failures, so three members survive one and five survive two; stored data should stay small. [own: sizing arithmetic and a planning figure for data size]
## Choose
- Use consensus only for the small set of decisions that need it: leader election, locks, configuration and membership. Keep bulk data out of it. [cite: paper:zookeeper]
- Run an existing coordination service or a managed consensus component rather than writing a protocol; a production-grade version needs far more than the core algorithm. [cite: paper:paxos-made-live]
- Prefer a protocol you can reason about: a leader replicates a log, and progress needs a majority of members to be up and connected. [cite: paper:raft]
- If you must understand the core agreement rule itself, read the short single-decree description. [cite: paper:paxos-made-simple]
- Viewstamped replication is a leader-and-log protocol close to Raft; either is a sound base. [cite: paper:viewstamped-replication-revisited]
- Attach a lease to every leadership or lock claim and a fencing token to every write the holder issues, so a paused or partitioned holder cannot act after its lease ended. [cite: paper:leases] [cite: paper:chubby-lock-service-loosely]
- Set timeouts on the assumption that the network is only eventually well-behaved: safety must hold always, liveness only when timing holds. [cite: paper:consensus-presence-partial-synchrony]
- Plan the voting group on purpose: the minority side of a cut stalls, membership change is the least proven path, and one flaky link can keep leadership bouncing between two members, so test with asymmetric network faults. [cite: ddia1:ch09 §Limitations of consensus]
- Choose a primary-order broadcast over one consensus instance per slot when the primary pipelines several outstanding updates that each depend on the one before: after a leader change the new leader first adopts the most complete history seen in a quorum, brings followers up to it, and only then broadcasts new changes. Return to a slot-per-command log when commands are self-contained and independent. [cite: paper:zab-primary-backup-broadcast]
## Avoid
- Building your own consensus layer for a feature that a coordination service already covers. [cite: paper:paxos-made-live]
- Relying on a lock without a fencing token at the resource it guards. [cite: paper:chubby-lock-service-loosely]
- Expecting any deterministic protocol to always terminate in an asynchronous network with a failure; design for timeouts and retries instead. [cite: paper:impossibility-distributed-consensus-one]
- Putting every read through the consensus path when only writes need ordering; serve reads locally where staleness is acceptable. [cite: paper:zookeeper]
## Trade-offs
Reverse when the decision can be made by one owner with no failover need: a single node or database lock is then simpler than a consensus cluster.
Agreement costs at least one round trip to a majority per decision and loses availability when a majority is unreachable. Longer leases reduce renewal traffic but lengthen failover.
## Failure modes
- Leader flapping from tight timeouts. Detect with the leader change count per hour and election timeout alerts.
- Split brain from a stale lock holder. Detect with writes rejected by the fencing check and a fencing token regression counter.
- Quorum lost. Detect with the member health gauge below majority and request error rate on the coordination client.
## Alternatives
- Database advisory locks plus an epoch column incremented on each takeover, used as the fencing token, on one primary, built with db-postgres.
- Leader election through a cluster scheduler's lease object, built with infra-kubernetes; the lease alone does not fence, so use its transition counter or resource version as the token.
