---
id: partition-behavior-per-operation
cite: paper:brewer-s-conjecture-feasibility
evidence: strong
thresholds: derived
decision: for each operation, whether it refuses or answers with possibly old data when the network between replicas is cut
tools: none
related: consistency-model-choice, leaderless-quorum-stores, multi-region-write-topology, partition-mode-and-recovery, crdt-state-vs-operation-and-invariant-limits
---
## When
Preconditions: Data is replicated across failure domains, and for each operation you can say what a wrong or a missing answer costs. [own: the per-operation cost is the deciding input]
Scale: This matters once replicas sit in more than 1 zone or region, since a link cut is then a routine event. [own: with one zone only host failures need this reasoning]
## Choose
- Plan the repair as well as the refusal: log what each side accepted during the cut and restore broken invariants with compensating actions once it heals. [cite: paper:cap-twelve-years-later]
- Decide per operation, not per system: refuse writes that must not conflict (a balance debit) and answer reads that can be old (a profile view). [cite: paper:brewer-s-conjecture-feasibility]
- Use the precise definitions: consistency means one up-to-date copy as seen by all, availability means every request to a live node gets an answer, and both cannot hold while messages are lost. [cite: paper:brewer-s-conjecture-feasibility]
- Where an answer may be old, state the staleness bound for normal operation in the contract, and say it lapses during a cut: staleness is bounded only while messages arrive within a known time. [cite: paper:brewer-s-conjecture-feasibility]
- Assume safety must hold under any delay and liveness only once the network behaves, and choose which of your operations may wait. [cite: paper:consensus-presence-partial-synchrony]
- Rehearse the cut in a game day with each operation, and record which ones refused. [own: written intent differs from behavior until measured]
- Expect clients that cannot reach the elected master of a lock service to lose their session after the lease plus a grace period (45 s default in the paper). [cite: paper:chubby-lock-service-loosely]
- Let the application pick per session which of read your writes, monotonic reads, writes follow reads and monotonic writes it needs; the client carries the versions it has read and written and accepts only a server that holds them, so under a cut a session may find no acceptable server for that guarantee. [cite: paper:session-guarantees-weakly-consistent]
- Also decide each operation's behaviour with no partition at all: waiting for replicas before answering buys consistency with latency on every request, a cost paid daily rather than only during a cut. [cite: paper:consistency-tradeoffs-modern-distributed]
- Keep an operation writable on both sides of a cut only if its data type merges deterministically, such as per-replica increment counters or a set whose adds and removes carry unique tags; replicas that received the same updates then converge with no coordination. [cite: paper:comprehensive-study-convergent-commutative]
## Avoid
- Describing a database as CP or AP as a whole: the answer differs per operation and per setting. [own: one store offers both through its per-request options]
- Reading the theorem as a rule about latency or normal operation; it concerns behavior during a partition. [own: the trade-off appears only while messages are lost, so normal-operation latency is a separate cost]
## Trade-offs
Refusing keeps one history and costs errors during a cut; answering keeps service running and costs reconciliation afterwards.

Reversal trigger: Move an operation from refuse to answer-stale when refusals during partitions exceed 0.1% of requests and the data tolerates 1 minute of staleness. [own: 0.1 percent refusals is a typical availability allowance]

## Failure modes
- An operation behaves opposite to its written intent. Detect it with fault-injection tests of the cut, comparing refusal rate and conflict rate.
- Staleness beyond the stated bound. Detect it with replica lag percentiles against the bound.
## Alternatives
- Single-writer leader with synchronous follower, a PostgreSQL technique (the db-postgres module ships one server and no replication topology).
- Quorum replication on a leaderless store; none in tree.
- Replicated state machine for the few strict operations; none in tree.
