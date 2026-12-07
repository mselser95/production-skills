---
id: replication-protocol-fault-model
cite: paper:paxos-made-simple
evidence: strong
thresholds: derived
decision: which replication protocol and fault model a replicated log needs: crash-only majority agreement, or Byzantine tolerance
tools: infra-kubernetes
related: consensus-when-you-need-it, replicated-state-machine-scope, leader-failover-and-sync-replication
---
## When
Preconditions: You already decided that a small set of state must be agreed by several replicas, and you can say who runs the replicas: one team that can audit them, or several parties that cannot. Nodes either stop or are suspected to lie. [own: the trust boundary, not the protocol, picks the fault model]
Scale: Cluster of 3 to 7 members; above that every decision waits for a larger quorum and the leader's fan-out grows. [own: planning range for a log-replicated cluster]
## Choose
- Run a crash-fault protocol with majority quorums: any two majorities share a member, so a value chosen by one majority is seen by every later proposer that reaches a majority. [cite: paper:paxos-made-simple]
- Make acceptors write the promised proposal number and any accepted value to stable storage before replying; a restarted acceptor that forgot them can accept two different values for one slot. [cite: paper:paxos-made-simple]
- Run one stable leader for a sequence of slots, so the steady state needs a single round trip to a majority and contention between proposers appears only at election time. [cite: paper:paxos-made-simple]
- Use a view-based design (a primary, a view number, a view-change step) when the team wants one protocol to implement end to end that includes membership change and state transfer for a replica that fell behind. [cite: paper:viewstamped-replication-revisited]
- Take a replica that lost its disk through a recovery step that rebuilds its state from a quorum, and keep it out of voting until it has caught up. [cite: paper:viewstamped-replication-revisited]
- Move to Byzantine tolerance only when replicas belong to parties that do not trust each other: it needs 3f+1 replicas for f faulty ones, against 2f+1 for crash faults, and three message phases per request. [cite: paper:practical-byzantine-fault-tolerance]
- Authenticate replica-to-replica messages with symmetric MACs between pairs in the normal path and keep public-key signatures for the rare view change, as that design does, if a Byzantine protocol is unavoidable. [cite: paper:practical-byzantine-fault-tolerance]
## Avoid
- Choosing a Byzantine protocol to guard against bugs or bit rot in replicas that run the same code: a shared defect fails all replicas alike, so the extra replicas buy nothing. [own: identical software fails identically on every replica]
- Counting a replica as live for quorum purposes while its disk state is unverified after a crash; it may vote against an earlier promise. [cite: paper:viewstamped-replication-revisited]
- Letting every proposer start rounds whenever a timeout fires; two proposers can keep preempting each other with higher numbers and no value is ever chosen. [cite: paper:paxos-made-simple]
## Trade-offs
Majority agreement costs one round trip to a majority per decision and stops when a majority is unreachable; Byzantine agreement costs f more replicas than the crash model for f tolerated faults (3f+1 against 2f+1), more rounds, and more cryptographic work per message. Reverse to crash-only when the parties turn out to share an operator and an audit trail exists.
## Failure modes
- Dueling proposers or an election storm. Detect with the leader-change count per hour and the ratio of rejected to accepted prepare messages.
- A recovering replica votes from stale state. Detect with a recovery-in-progress gauge that must be nonzero before any vote from that replica is counted.
- Quorum lost. Detect with healthy-member gauge below majority and client commit latency going to timeout.
## Alternatives
- Use a coordination service on a cluster scheduler instead of running the protocol yourself, built with infra-kubernetes; the lease and election objects are the entry point.
- Single primary with a synchronous standby on one database, built with db-postgres: no automatic safe election, so it wins only when an operator can promote.
- Byzantine protocol libraries: none in tree.
