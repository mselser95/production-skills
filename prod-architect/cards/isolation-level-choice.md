---
id: isolation-level-choice
cite: paper:ansi-sql-isolation-critique
evidence: strong
thresholds: derived
decision: which transaction isolation level each workload runs at, and whether to pay for serializable
tools: db-postgres, db-mongo
related: idempotency-and-retries, cross-service-transactions, distributed-commit-protocols, serializable-implementation-choice, serializable-snapshot-retry-design, snapshot-isolation-anomaly-handling, transaction-unit-and-savepoints, application-validations-vs-database-constraints, isolation-verification-by-history-checking, lost-update-prevention-choice, phantom-and-overlap-constraint-choice, deadlock-avoidance-and-lock-ordering
---
## When
Preconditions: One relational database holds the invariant, you can list the read-then-write sequences that must not interleave, and the application can re-run a whole transaction after an abort. [own: the checklist is our review practice]
Scale: Anomalies need only 2 transactions touching the same rows, so the question applies to any table with concurrent writers; the cost of serializable grows with overlapping read sets. [own: reasoning from the definition, no source figure]
## Choose
- Start from the database default for plain CRUD and write down which anomaly each hot path can still suffer. [cite: paper:ansi-sql-isolation-critique] [tools: db-postgres]
- Use snapshot isolation for read-mostly work, since readers do not block writers; run long reports on a replica, because a long snapshot on the primary holds back cleanup of dead rows. [cite: paper:ansi-sql-isolation-critique] [tools: db-postgres]
- Pick serializable for any transaction that reads a set of rows, decides, then writes a different row. Example: two approvers each check that the budget has one unit left and each release it; both pass under snapshot isolation. [cite: paper:making-snapshot-isolation-serializable] [tools: db-postgres]
- Where the engine offers serializable on top of snapshots, prefer it to hand-placed locks: it aborts a transaction when two consecutive read-write dependencies appear, a conservative test that also aborts some safe transactions. [cite: paper:serializable-snapshot-isolation] [cite: paper:ssi-postgresql] [tools: db-postgres]
- Retry the whole transaction on serialization failure (40001) and on deadlock (40P01), with a capped count and jittered backoff. [own: cap and jitter are our retry hygiene] [tools: db-postgres]
- Reverse to select-for-update on the narrow hot rows when the serialization-failure rate stays high because a few rows are contended. [own: reversal rule from operating practice] [tools: db-postgres]
```sql
BEGIN ISOLATION LEVEL SERIALIZABLE;
-- read the guarded set, decide, write
COMMIT;
-- on SQLSTATE 40001 or 40P01: roll back, retry the whole block
```
- Retry only errors that can clear by themselves (deadlock, serialization failure, dropped connection, failover); a constraint violation fails again, and a commit whose acknowledgement was lost may already have applied, so carry a request id the database deduplicates and keep non-database side effects out of the retried block. [cite: ddia1:ch07]
- In an optimistic multiversion engine the isolation level decides how much is checked at commit and not how long locks are held: snapshot needs no validation, repeatable read re-checks the rows read, serializable also re-checks scanned ranges for phantoms; so the stronger level costs commit-time work and aborts instead of blocking, and its abort rate is what to measure before choosing it. [cite: paper:hekaton-memory-optimized-oltp]

## Avoid
- Trusting level names alone: the same name behaves differently across engines, so test the anomaly you care about on your engine. [cite: paper:ansi-sql-isolation-critique]
- Assuming multi-document transactions in a document store are serializable; they give snapshot isolation, so write skew still happens. [own: engine behaviour known from its documentation] [tools: db-mongo]
- Retrying a single statement, or retrying without a cap, which turns contention into a storm. [own: retry hygiene from operating practice]
## Trade-offs
Serializable removes write skew at the price of aborts and tracking memory. Weaker levels abort less but move correctness into application checks that are easy to forget.

Reversal trigger: Move a workload to serializable when write skew is found in over 1 invariant, and back to a lower level when serialization aborts exceed 5% of transactions. [own: one proven anomaly on an invariant is enough to pay for serializable, and assuming each abort costs one full retry, 5 percent aborts add 5 percent load; peak abort rate decides]

## Failure modes
- Silent write skew under snapshot isolation. Detect it with a periodic invariant query alarming on any violation.
- Retry storm after moving to serializable. Detect it with the serialization-failure counter above 5 percent of commits for 5 minutes. [own: alert threshold is our heuristic]
- Old snapshots bloating storage. Detect it with oldest-transaction age above 60 seconds. [own: alert threshold is our heuristic]
## Alternatives
- Row locks with select-for-update on the guarded rows, in db-postgres.
- A unique or exclusion constraint making the invariant a schema fact, in db-postgres.
- Document-store transactions with the same retry duty, in db-mongo.
