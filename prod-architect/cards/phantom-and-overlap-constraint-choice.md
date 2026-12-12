---
id: phantom-and-overlap-constraint-choice
cite: paper:serializable-snapshot-isolation
evidence: moderate
thresholds: derived
decision: how to enforce "no two rows may match this range or overlap" when the check reads rows that do not exist yet
tools: db-postgres, db-mysql
related: snapshot-isolation-anomaly-handling, serializable-implementation-choice, application-validations-vs-database-constraints, isolation-level-choice, serializable-snapshot-retry-design
---
## When
Preconditions: An invariant is a query over a range (no overlapping booking, at most N seats sold, username not taken) and the check-then-insert pair runs in two concurrent requests; you know whether the range can be expressed as a key. [own: a lock on a row that does not exist locks nothing]
Scale: With 2 or more concurrent inserters into the same range per second the race is routinely reachable; below that it hides until a promotion or retry burst. [own: the threshold is a planning figure for when the race stops being theoretical]
## Choose
- Prefer a declarative constraint the engine enforces at write time: a unique index for exact keys, an exclusion constraint on a range type for overlaps. [own: the engine sees the conflicting row even when the application cannot] [tools: db-postgres]
- If the range can be cut into fixed slots, materialize the slots as rows and insert with a unique key, so a phantom becomes a plain key conflict. [own: converting the absent row into a present one is a standard workaround]
- Otherwise lock a parent row that every competing transaction must touch first (the room, the account, the event), then check and insert. [own: serializing on the parent trades concurrency for simplicity] [tools: db-postgres, db-mysql]
- Use the serializable level when no constraint expresses the rule; snapshot-based serializability tracks reads of the predicate and aborts one transaction, which needs a retry loop. [cite: paper:serializable-snapshot-isolation] [tools: db-postgres]
- On the lock-based engines, range reads at the strict level take gap or next-key locks that block inserts into the range; know that those locks also block unrelated inserts. [own: gap locking is coarse and surprises writers] [tools: db-mysql]
## Avoid
- Select count, compare in code, insert, at any level below serializable. [cite: paper:serializable-snapshot-isolation]
- Enforcing the rule only in a framework validation. [own: two requests both pass validation before either commits]
- Pre-creating slot rows just so a range check has rows to lock, when a constraint or the serializable level is available: the slot table is easy to get wrong and ties a locking trick into the schema; use it only when neither exists. [cite: ddia1:ch07]

## Trade-offs
Constraints are cheap and exact but only cover rules the engine can express. Parent-row locks are simple and cap throughput per parent. Serializable is general and costs aborts plus predicate-tracking memory. Reverse toward serializable when the number of hand-built workarounds exceeds what a reviewer can keep in mind.

Reversal trigger: Move from a lock on the range to a database exclusion constraint when over 1 writer per second targets the same range; use serializable when no constraint type fits. [own: one write per second on a range makes lock contention visible]

## Failure modes
- Duplicate or overlapping rows appear. Detect with a scheduled query that searches for overlaps or counts above the limit.
- Abort rate climbs after enabling serializable. Detect with serialization-failure count per endpoint.
- Deadlocks between gap-lock holders. Detect with the engine's deadlock counter.
## Alternatives
- Unique index on a derived slot key in db-postgres, covers fixed-slot rules.
- Single writer per resource via a queue on broker-kafka, serializing all requests for that resource.
