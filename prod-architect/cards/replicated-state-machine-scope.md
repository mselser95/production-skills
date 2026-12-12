---
id: replicated-state-machine-scope
cite: paper:implementing-fault-tolerant-services
evidence: strong
thresholds: derived
decision: what a replicated state machine guarantees, and whether to pay for Byzantine fault tolerance
tools: broker-kafka
related: consensus-when-you-need-it, ordering-and-clocks, deterministic-transaction-ordering, event-sourcing-and-cqrs, replication-protocol-fault-model, byzantine-vs-crash-fault-tolerance, leaderless-vs-leader-consensus-multi-region
---
## When
Preconditions: You are considering replicating a service by feeding every replica the same ordered commands, and you can state whether failures are crashes only or include arbitrary or malicious behavior. [own: the fault model is the first input]
Scale: Crash faults need 2f+1 replicas to keep making progress through f failures; Byzantine faults need 3f+1, so one tolerated fault means 3 versus 4 replicas. [cite: paper:consensus-presence-partial-synchrony] [cite: paper:practical-byzantine-fault-tolerance] [own: the example count is arithmetic on those bounds]
## Choose
- Treat the service as a deterministic state machine: same start state and same ordered inputs give the same state and outputs on every replica. [cite: paper:implementing-fault-tolerant-services]
- Order commands through one agreed log, using a consensus protocol, and apply them in log order. [cite: paper:implementing-fault-tolerant-services]
- Remove nondeterminism before replicating: take time, random values and external reads at the leader and put the result in the command. [own: replicas diverge on any local clock or random read]
- Assume crash faults inside one organisation, whose machines are operated by the same people, and use a majority protocol. [own: Byzantine behavior needs an adversary inside the trust boundary]
- Reach for Byzantine tolerance only when replicas are run by parties who do not trust each other and cannot be audited, accepting 3f+1 replicas and extra message rounds. [cite: paper:practical-byzantine-fault-tolerance] [own: planning rule for the trust boundary]
- Use a coordination service or database that already implements the log rather than building one. [own: protocol bugs are costly and subtle]
- Number the ordered log without gaps: a receiver that sees a jump knows an entry is missing and holds later ones until the gap fills, which clock or Lamport stamps cannot signal; order is fixed at delivery, so nothing lands behind an applied entry. [cite: ddia1:ch09 §Implementing total order broadcast using linearizable storage]
- When the primary computes incremental state changes that are valid only on top of the previous state, and not self-contained commands, require the log to keep the primary's order: changes from one primary are delivered in the sequence it issued them, and a new primary's changes follow the complete history of the earlier ones. A protocol that lets a new proposer fill log slots independently can deliver a later change without the earlier one it depends on. [cite: paper:zab-primary-backup-broadcast]
## Avoid
- Believing replication gives correctness; if the command logic is wrong, every replica is wrong identically. [own: replication copies the behavior, good or bad]
- Nondeterministic commands such as reading the local clock inside apply. [own: this causes silent replica divergence between nodes]
- Byzantine protocols to guard against bugs or bit flips alone; checksums, testing and diverse implementations fit those. [own: this is the wrong tool for benign faults]
- Expecting a replicated log to scale writes; every command still passes through one ordering point. [own: a single sequencer limits write throughput]
## Trade-offs
Crash-fault replication costs a majority round per command and gives availability while a majority lives. Byzantine tolerance costs more replicas and a quadratic message pattern in the replica count for the agreement phases, which limits cluster size. [cite: paper:practical-byzantine-fault-tolerance] No module in tree implements a replicated state machine; db-postgres offers streaming replication, which is leader-based log shipping rather than a consensus protocol, and infra-kubernetes only deploys software you bring. Reverse to Byzantine tolerance only when a participant can lie to others and nobody can audit it; reverse away from replication when one node with fast restore meets the availability goal.

Reversal trigger: Add Byzantine tolerance only for replicas outside one trust domain with at least 4 nodes; stay with 3 crash-tolerant nodes otherwise. [own: 3f+1 against 2f+1 gives 4 against 3 nodes at f of one]

## Failure modes
- Replica divergence from a nondeterministic command. Detect by comparing state checksums at the same log index.
- Loss of majority halts progress. Detect with a leader-absent alarm and replica count in quorum.
- A slow leader or a lost quorum member stalls commit; one slow follower does not in a majority protocol. Detect with commit latency percentile and quorum membership.
- Stale reads served by a follower. Detect with a read-after-write probe; fix by a read-index round through the leader or a leader lease.
## Alternatives
- Single primary with replicas, a PostgreSQL technique (the db-postgres module ships one server and no replication topology): wins when asynchronous or quorum-synchronous log shipping meets the recovery objective.
- Log-based broker, built with broker-kafka: wins when ordered replay for consumers is the need, not a replicated service; its 3-controller, 3-broker layout is documented and statically checked but NOT run locally, and development is one combined node.
- Consensus library or coordination service: none in tree.
