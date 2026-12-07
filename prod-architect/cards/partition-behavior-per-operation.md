---
id: partition-behavior-per-operation
cite: paper:brewer-s-conjecture-feasibility
evidence: strong
thresholds: derived
decision: for each operation, whether it refuses or answers with possibly old data when the network between replicas is cut
tools:
related: consistency-model-choice, leaderless-quorum-stores, multi-region-write-topology
---
## When
Preconditions: Data is replicated across failure domains, and for each operation you can say what a wrong or a missing answer costs. [own: the per-operation cost is the deciding input]
Scale: This matters once replicas sit in more than 1 zone or region, since a link cut is then a routine event. [own: with one zone only host failures need this reasoning]
## Choose
- Decide per operation, not per system: refuse writes that must not conflict (a balance debit) and answer reads that can be old (a profile view). [cite: paper:brewer-s-conjecture-feasibility]
- Use the precise definitions: consistency means one up-to-date copy as seen by all, availability means every request to a live node gets an answer, and both cannot hold while messages are lost. [cite: paper:brewer-s-conjecture-feasibility]
- Where an answer may be old, state the staleness bound in seconds in the contract, since the paper shows a bounded-delay guarantee is reachable when timing is partly predictable. [cite: paper:brewer-s-conjecture-feasibility]
- Assume safety must hold under any delay and liveness only once the network behaves, and choose which of your operations may wait. [cite: paper:consensus-presence-partial-synchrony]
- Rehearse the cut in a game day with each operation, and record which ones refused. [own: written intent differs from behavior until measured]
- Expect a lock or config service built on consensus to serve only the side that holds a majority, so clients in the minority lose their sessions. [cite: paper:chubby-lock-service-loosely]
## Avoid
- Describing a database as CP or AP as a whole: the answer differs per operation and per setting. [own: one store offers both through its per-request options]
- Reading the theorem as a rule about latency or normal operation; it concerns behavior during a partition. [cite: paper:brewer-s-conjecture-feasibility]
## Trade-offs
Refusing keeps one history and costs errors during a cut; answering keeps service running and costs reconciliation afterwards.
## Failure modes
- An operation behaves opposite to its written intent. Detect it with fault-injection tests of the cut, comparing refusal rate and conflict rate.
- Staleness beyond the stated bound. Detect it with replica lag percentiles against the bound.
## Alternatives
- Single-writer leader with synchronous follower in db-postgres.
- Quorum replication on a leaderless store; none in tree.
- Replicated state machine for the few strict operations; none in tree.
