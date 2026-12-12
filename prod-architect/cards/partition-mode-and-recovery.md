---
id: partition-mode-and-recovery
cite: paper:cap-twelve-years-later
evidence: moderate
thresholds: derived
decision: how a service detects a partition, which operations it keeps running in a degraded partition mode, and how it repairs state and invariants when the sides reconnect
tools: db-postgres, broker-kafka
related: partition-behavior-per-operation, causal-consistency-across-regions
---
## When
Preconditions: The service has replicas or sites that can lose contact while each still serves users, and you can list the invariants each operation could break if both sides accept it. [own: the invariant list drives the partition plan]
Scale: Plan an explicit partition mode when a cut lasting more than the request timeout happens at least yearly between sites; for a single-site service behind one database, refusing during the outage is cheaper. [own: rare short cuts do not repay recovery code] Numeric bar: cuts over 30 s, once a year or more. [own: thirty seconds is a usual request timeout, so shorter cuts pass unseen]
## Choose
- Treat the choice between consistency and availability as one made only while a partition lasts, and per operation, not as a permanent label for the whole system. [cite: paper:cap-twelve-years-later]
- Decide the partition explicitly: a request that times out waiting for the other side is the moment to choose, so the timeout is a design parameter, not an accident. [cite: paper:cap-twelve-years-later]
- In partition mode, keep running only operations whose effects can be repaired later, and delay or refuse those that would break an invariant you cannot restore. [cite: paper:cap-twelve-years-later]
- Log every operation accepted during the partition with enough intent to replay it, because recovery merges histories, not just final values. [own: final values hide which side caused a violation] [tools: broker-kafka]
- On reconnect, merge state first and then fix broken invariants with compensating actions such as refunds, apologies or manual review queues. [cite: paper:cap-twelve-years-later]
- Bound what each side may do alone, for example a spend limit per side, so the worst-case compensation is known in advance. [own: a cap turns unbounded risk into budgeted risk]
## Avoid
- Picking one letter of CAP for the whole product; it hides the operations that could have stayed available and the ones that never should have. [cite: paper:cap-twelve-years-later]
- A recovery plan that only takes the latest timestamp per key; it silently loses one side's work and cannot restore cross-key invariants. [own: per-key overwrite ignores invariants spanning keys]
- Entering partition mode without telling the user, when the operation's result is provisional. [own: hidden provisional results become support tickets]
## Trade-offs
Partition mode keeps revenue paths open during cuts at the cost of recovery code, compensation policy and audit logs that must be tested before they are needed. Refusing during a partition costs availability but needs no merge logic. Reverse toward refusal when compensation is impossible or illegal (a trade cannot be un-executed with the counterparty); reverse toward a richer partition mode when measured partition minutes per year times revenue per minute exceeds the cost of building recovery.

Reversal trigger: Build an explicit partition mode when cuts longer than the request timeout, for example 30 s, occur at least once a year; otherwise fail closed. [own: 30 s is a common request timeout, so shorter cuts hide]

## Failure modes
- Partition never formally detected, so both sides act as if connected and the merge finds conflicts nobody logged. Detect with a heartbeat-loss alarm per site pair that also flips a partition-mode flag.
- Compensation backlog after recovery outgrows the team. Detect with count and age of open compensation items.
- Recovery code untested because partitions are rare. Detect by a scheduled game day that cuts the link and asserts invariants after merge.
## Alternatives
- Single primary that refuses writes when the minority side cannot reach it, built with db-postgres: wins when compensation is impossible.
- Durable operation log replayed at merge, built with broker-kafka: wins when recovery must reconstruct intent.
- Convergent replicated data types that need no merge step: none in tree.
