---
id: serializable-implementation-choice
cite: paper:end-of-an-architectural-era
evidence: moderate
thresholds: derived
decision: which mechanism delivers serializable behaviour for a given workload: serial execution, snapshot isolation with dependency tracking, two-phase locking or optimistic validation
tools: db-postgres, db-mysql
related: isolation-level-choice, cross-service-transactions, idempotency-and-retries, consistency-model-choice, serializable-snapshot-retry-design, snapshot-isolation-anomaly-handling, phantom-and-overlap-constraint-choice, deadlock-avoidance-and-lock-ordering, lock-granularity-and-intention-locks
---
## When
Preconditions: isolation-level-choice has already decided that serializable is needed; you now choose the mechanism from the measured transaction duration, rows touched and conflict rate on the hot rows. [own: this card starts where the level decision ends]
Scale: With abort probability a per attempt, expected attempts per commit are 1/(1-a) and a cap of k attempts fails with probability a^k: a = 5% and k = 3 fails 0.0125% of transactions at 1.05 attempts per commit. [own: geometric-series arithmetic that assumes independent attempts]
## Choose
- Serial execution, one thread per partition: when transactions are short, data fits in memory and none spans partitions; throughput is bounded by one core per partition. [cite: paper:end-of-an-architectural-era]
- Snapshot isolation with dependency tracking: readers never block writers, and a transaction aborts when it sits between two read-write dependencies (one in, one out), a test that also aborts some safe transactions. [cite: paper:serializable-snapshot-isolation] [tools: db-postgres]
- Two-phase locking: reads take shared and writes exclusive locks held to commit; predictable, but readers block writers and deadlocks need a detector (the other named engine's serializable level adds shared locks to reads). [own: shared read locks held to commit make writers wait for readers and readers for writers] [tools: db-mysql]
- Optimistic validation: run without locks, check at commit that nothing read has changed, abort otherwise; it wins when conflicts are rare and loses when the abort probability a makes 1/(1-a) large. [own: the formula in the Scale line decides]
- Choose by contention shape: low conflict and short transactions favour optimistic or snapshot-based; a few very hot rows favour locking those rows, which matches the reversal rule of isolation-level-choice (try the engine's serializable first, narrow to row locks only if aborts concentrate on few rows). [own: reconciles this card with the neighbouring card]
- Size the retry cap k from a^k against your error budget; the retry loop itself is described in isolation-level-choice. [own: only the sizing is added here]
- Serial execution needs each transaction submitted whole, as one stored routine, because statement-by-statement round trips would leave the single thread idle; if replicas re-run the routine it must be deterministic, so time and random values come from the engine. [cite: ddia1:ch07]
- Run optimistic transactions in three phases, reading and computing in a private workspace, validating against transactions that committed meanwhile, then writing; adopt it only when conflicts are rare, since each conflict discards the whole workspace. [cite: paper:optimistic-methods-concurrency-control]
- Under two-phase locking, organise locks as a hierarchy (table, then page or row) with intention modes on the ancestors, so a scan that reads most of a table takes one table lock instead of a lock per row while point writers still lock single rows. [cite: paper:granularity-of-locks]
- For a memory-resident engine with short transactions and low conflict, use multiversion optimistic execution: each row version carries a begin and an end timestamp, reads take no locks, and at commit the transaction re-checks that what it read is still visible and that no new rows entered its scanned ranges; it may read a version from a transaction still validating by taking a commit dependency, and aborts if that transaction aborts. Go back to locking when a few hot rows push the validation abort rate up. [cite: paper:hekaton-memory-optimized-oltp]

## Avoid
- A transaction that waits on a network call while open. [own: it extends the conflict window by the call's latency]
- Choosing a mechanism before measuring the conflict rate. [own: all four are right for some contention shape]
## Trade-offs
Serial execution gives simplicity and speed on one partition and nothing across partitions; tracking gives concurrency and costs aborts and bookkeeping memory; locking gives predictable waits and costs throughput; optimistic validation gives cheap success and wasted work on failure. Reverse when attempts per commit rise well above 1 or lock waits take a large share of latency.

Reversal trigger: Use serial execution when transactions finish in under 1 ms and data fits memory; use dependency tracking when abort rate stays under 5%. [own: 1 ms transactions make single-threaded execution competitive]

## Failure modes
- Abort storm under contention. Detect with serialization failures per second and the retry histogram.
- Deadlocks. Detect with the deadlock counter and lock wait p99.
- Retries amplify load. Detect with transactions started per transaction committed (the 1/(1-a) of the formula).
## Alternatives
- Snapshot-based serializable level, built with db-postgres.
- Locking engine with repeatable read plus explicit locks, built with db-mysql.
- Deterministic transaction scheduler: none in tree.
