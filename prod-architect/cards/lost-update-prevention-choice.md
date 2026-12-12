---
id: lost-update-prevention-choice
cite: paper:ansi-sql-isolation-critique
evidence: moderate
thresholds: derived
decision: which mechanism stops two read-modify-write cycles on one row from overwriting each other
tools: db-postgres, db-mysql, db-dynamodb
related: isolation-level-choice, snapshot-isolation-anomaly-handling, serializable-snapshot-retry-design, application-validations-vs-database-constraints, lock-granularity-and-intention-locks, key-value-table-key-design
---
## When
Preconditions: Code reads a value, computes in the application, and writes it back, and you know which rows are written by more than one request path and how long the read-to-write window is. [own: the window length decides how often two cycles overlap]
Scale: A row updated 50 times per second with a 20 ms window has on average 1 overlapping cycle, so the bug fires constantly rather than rarely. [own: 50 x 0.02 s = 1 concurrent cycle on average]
## Choose
- Push the arithmetic into the statement (set the column to itself plus a delta) whenever the new value is a function of the old one; no read leaves the database, so no window exists. [own: removing the window beats guarding it] [tools: db-postgres, db-mysql]
- When the new value needs application logic, add a version column and write with a condition on the version read; zero rows affected means someone else won and the caller re-reads and retries. [own: compare-and-set is the portable form of optimistic control] [tools: db-postgres, db-mysql]
- When conflicts are frequent and the row is cheap to lock, read it with a row lock so the second cycle waits instead of failing, and keep the lock only until commit. In PostgreSQL the blocked updater proceeds after the wait at read committed, but at repeatable read it waits and then aborts with a serialization failure, so the caller needs a retry there. [own: waiting beats retry storms at high contention; the abort-or-proceed split is engine behaviour to confirm in its docs] [tools: db-postgres]
- Use the serializable level when the write depends on several rows and budget retries; the snapshot-based engines detect the read-write dependency and abort one side. [cite: paper:serializable-snapshot-isolation]
- Check what your engine does at its default level: the ANSI wording does not name lost update, and engines differ, so PostgreSQL aborts the second writer at repeatable read while MySQL InnoDB at its default level lets a plain read-then-write overwrite silently; MariaDB 11.6 and later reportedly detect it under their snapshot isolation, so verify with the release notes. [own: engine-specific behaviour, confirm in each engine's docs] [tools: db-postgres, db-mysql]
- For a long read-modify-write that spans user think time, validate at commit that what was read is unchanged and restart on conflict; give a transaction that keeps restarting exclusive access, since restart alone can starve it. [cite: paper:optimistic-methods-concurrency-control]
## Avoid
- Read, compute, write inside one transaction and assuming the transaction made it safe. [cite: paper:ansi-sql-isolation-critique]
- Caching the read value across requests and writing it back later without a version check. [own: the window then grows from milliseconds to minutes]
- Last-write-wins on a replicated or multi-leader row used as a counter or balance. [own: concurrent increments on two leaders collapse into one]
- Trusting a conditional update on an engine whose condition can read from an old snapshot: the condition can pass although another write already landed, so check the rows-affected count and test it under concurrent writers before relying on it. [cite: ddia1:ch07]

## Trade-offs
Atomic statements are the cheapest and least general. Version checks cost a retry path in every caller. Row locks cost throughput on hot rows. Reverse the choice when version-conflict retries exceed a few percent of writes on one endpoint: move to a lock or restructure the data so writers touch different rows.

Reversal trigger: Move from optimistic version checks to row locks when conflict retries exceed 10% of updates on a row. [own: a tenth of updates retried makes locking cheaper]

## Failure modes
- Silent lost updates. Detect by a periodic reconciliation query comparing a counter with the sum of its source events, and alert on any drift.
- Retry storm on one hot row. Detect with conditional-write miss rate per key and alert when it rises above the endpoint baseline.
- Lock queue on a hot row. Detect with lock wait time per table and active-lock waiters.
## Alternatives
- Serializable level in db-postgres, wins when the invariant spans several rows.
- Event-sourced append in event-sourcing-and-cqrs removes the overwrite entirely; broker-kafka carries the events.
- Single-writer ownership per key through shard-assignment-function; none in tree as a module.
- Conditional write on a version attribute in a managed key-value table, built with db-dynamodb (the update carries `version = :expected`, and a failed condition is a business outcome that is never retried): wins when the invariant is one item; the unit proves it with interleavings built by hand on an emulator that serialises requests, not under real concurrent writers.
