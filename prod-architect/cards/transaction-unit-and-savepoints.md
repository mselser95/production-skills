---
id: transaction-unit-and-savepoints
cite: paper:transaction-concept
evidence: strong
thresholds: derived
decision: what to put inside one database transaction, when to use savepoints, and when a long activity must be split into several transactions
tools: db-postgres
related: isolation-level-choice, cross-service-transactions, durability-and-recovery, serializable-snapshot-retry-design, deadlock-avoidance-and-lock-ordering
---
## When
Preconditions: A request changes more than one row or table and must either fully happen or not at all; you know the longest the request can run and whether it calls anything outside the database. [own: both facts bound the transaction's lifetime]
Scale: Transactions that stay open for more than a few seconds, or hold row locks while calling a remote service, are the ones to split. [own: figure chosen here, assuming locks are contended] Numeric bar: open over 5 s. [own: five seconds open holds back the vacuum horizon]
## Choose
- Make the transaction the unit of atomic recovery: group the writes that must succeed together (an order, its lines, the stock decrement) and nothing else. [cite: paper:transaction-concept]
- Use a savepoint to undo part of a transaction, for example one failed optional step, without abandoning the work done before it. [cite: paper:transaction-concept] [tools: db-postgres]
- Split an activity that spans minutes, a human step or a remote call into a chain of short transactions, each durable on commit, with an explicit compensating action for each completed step, because the whole-activity undo that one transaction gives is gone. [own: a long activity cannot hold locks, so undo moves into application code]
- Commit durable state before sending any message that tells another party the work is done; a message sent before the commit can announce work that a crash then rolls back. [own: the recipient acts on state that never became durable]
- Keep read-only work and slow computation outside the write transaction: read, compute, then open a short transaction that checks a version and writes. [own: lock hold time is the cost, so shrink the window to the writes]
## Avoid
- Holding a transaction open across a network call or a user wait: the locks and the snapshot it holds stall other writers and keep old row versions alive. [own: open time drives lock waits and vacuum backlog]
- Treating a chain of committed transactions as one atomic unit; a failure midway leaves the earlier ones committed, so the chain needs compensations. [own: atomicity ends at each commit boundary]
## Trade-offs
One big transaction gives all-or-nothing and costs concurrency and retry cost on conflict; a chain gives concurrency and costs compensation logic and visible intermediate states. Reverse to a single transaction when the steps are all in one database and finish in tens of milliseconds, since compensations then cost more than the lock time they save.

Reversal trigger: Split a transaction open over 5 s or one that calls a remote service while holding locks; use savepoints when over 1 step in 20 can fail alone. [own: 5 s of open transaction holds vacuum horizon back]

## Failure modes
- Idle-in-transaction sessions pile up. Detect with the longest transaction age and the count of sessions idle in transaction.
- Compensation fails after a partial chain. Detect with a stuck-workflow gauge and a dead-letter count on the compensating step.
## Alternatives
- A workflow engine that persists each step: none in tree.
- One-database transactions with savepoints, built with db-postgres.
- Embedded store when one process owns all writes, built with db-sqlite.
