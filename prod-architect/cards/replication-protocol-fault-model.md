---
id: replication-protocol-fault-model
cite: paper:paxos-made-simple
evidence: strong
thresholds: derived
decision: how to build a crash-fault replicated log: Paxos-style or view-based, acceptor durability, recovery and leader rules (for Byzantine tolerance see replicated-state-machine-scope)
tools: infra-kubernetes
related: consensus-when-you-need-it, replicated-state-machine-scope, leader-failover-and-sync-replication, consensus-engineering-gap, byzantine-vs-crash-fault-tolerance, leaderless-vs-leader-consensus-multi-region
---
## When
Preconditions: You already decided that a small set of state must be agreed by several replicas, and you can say who runs the replicas: one team that can audit them. [own: the trust boundary, not the protocol, picks the fault model]
Scale: Cluster of 3 to 7 members; above that every decision waits for a larger quorum and the leader's fan-out grows. [own: planning range for a log-replicated cluster]
## Choose
- Run a crash-fault protocol with majority quorums: any two majorities share a member, so a value chosen by one majority is seen by every later proposer that reaches a majority. [cite: paper:paxos-made-simple]
- Make acceptors write the promised proposal number and any accepted value to stable storage before replying; a restarted acceptor that forgot them can accept two different values for one slot. [cite: paper:paxos-made-simple]
- Run one stable leader for a sequence of slots, so the steady state needs a single round trip to a majority and contention between proposers appears only at election time. [cite: paper:paxos-made-simple]
- Use a view-based design (a primary, a view number, a view-change step) when the team wants one protocol to implement end to end that includes membership change and state transfer for a replica that fell behind. [cite: paper:viewstamped-replication-revisited]
- Take a replica that lost its disk through a recovery step that rebuilds its state from a quorum, and keep it out of voting until it has caught up. [cite: paper:viewstamped-replication-revisited]
- Derive the replica count from the fault model: t fail-stop faults leave one correct output with t+1 replicas, while t arbitrary faults need 2t+1 replicas whose outputs are voted on, after agreement (agreement itself needs 3f+1 under arbitrary faults); both counts assume an agreement step already gave every correct replica the same requests in the same order. [cite: paper:implementing-fault-tolerant-services]
- When sizing quorums for a stated fault budget, check intersection phase by phase, not as one majority rule; the failure count tolerated then differs between replication and leader change. [cite: paper:flexible-paxos]
## Avoid
- Counting a replica as live for quorum purposes while its disk state is unverified after a crash; it may vote against an earlier promise. [cite: paper:viewstamped-replication-revisited]
- Letting every proposer start rounds whenever a timeout fires; two proposers can keep preempting each other with higher numbers and no value is ever chosen. [cite: paper:paxos-made-simple]
## Trade-offs
Majority agreement costs one round trip to a majority per decision and stops when a majority is unreachable. For Byzantine tolerance see replicated-state-machine-scope.

Reversal trigger: Add a membership-change path when a cluster must change size more than 1 time per quarter, rehearsed at least 2 times a year; keep durable acceptor state on disk with fsync at every promise. [own: one membership change a quarter is the minimum to rehearse the path]

## Failure modes
- Dueling proposers or an election storm. Detect with the leader-change count per hour and the ratio of rejected to accepted prepare messages.
- A recovering replica votes from stale state. Detect with a recovery-in-progress gauge that must be nonzero before any vote from that replica is counted.
- Quorum lost. Detect with healthy-member gauge below majority and client commit latency going to timeout.
## Alternatives
- Use a coordination service on a cluster scheduler instead of running the protocol yourself, built with infra-kubernetes; the lease and election objects are the entry point.
- Single primary with a synchronous standby on one database, a PostgreSQL technique (the db-postgres module ships one server and no replication topology): no automatic safe election, so it wins only when an operator can promote.
- Byzantine protocol libraries: none in tree.
