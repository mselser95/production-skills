---
id: serializable-implementation-choice
cite: paper:end-of-an-architectural-era
evidence: moderate
thresholds: derived
decision: how serializable isolation is obtained: two-phase locking, snapshot isolation with conflict detection, or single-threaded serial execution
tools: db-postgres, db-mysql
related: isolation-level-choice, cross-service-transactions, idempotency-and-retries, consistency-model-choice
---
## When
Preconditions: You have named the invariant that needs serializability (no double spend, unique booking, balance floor) and measured transaction length in milliseconds and the conflict rate on the hot rows. [own: invariant-first precondition, a judgement call of this card]
Scale: Serial execution suits transactions under 1 ms working on in-memory data; snapshot-based detection suits mixed workloads where conflicts hit under about 5% of transactions. [own: planning thresholds, a judgement call of this card]
## Choose
- Serial execution on one thread per partition when transactions are short, data fits in memory, and no transaction spans partitions; throughput is bounded by one core per partition. [cite: paper:end-of-an-architectural-era]
- Snapshot isolation plus detection of dangerous read-write patterns (aborts one transaction of a conflicting pair), so readers never block writers. [cite: paper:serializable-snapshot-isolation] [tools: db-postgres]
- Two-phase locking when reads and writes conflict often and long waits are acceptable; expect lower throughput and deadlocks. [cite: paper:making-snapshot-isolation-serializable] [tools: db-mysql]
- Whatever the engine, wrap serializable transactions in a retry loop with a cap of 3 attempts and jitter. [own: retry cap figure, a judgement call of this card] [tools: db-postgres]
- Keep serializable transactions under 100 ms and touching few rows to hold the abort rate below 1%. [own: planning figures, a judgement call of this card]
- Where one invariant needs it, take a row lock or a unique constraint on that row instead of raising the whole database level. [own: narrowest tool first, a judgement call of this card] [tools: db-postgres]
- Draw the transaction boundary around one invariant and its rows, so atomicity and durability cover exactly the unit the business cares about. [cite: paper:transaction-concept]
## Avoid
- Serializable with no retry handling: aborts reach users as errors. [own: abort is normal, a judgement call of this card]
- Long transactions that wait on a network call inside. [own: lock and conflict window, a judgement call of this card]
- Assuming a read committed default protects check-then-act code. [own: common bug, a judgement call of this card]
## Trade-offs
Serial execution gives simplicity and speed on one partition, no cross-partition work. Detection gives concurrency and costs aborts and bookkeeping memory. Locking gives predictable behaviour and costs throughput. Reverse to a narrower mechanism when the abort rate exceeds 5% or lock wait exceeds 10% of latency.
## Failure modes
- Abort storm under contention. Detect with serialization failure count per second and retry histogram.
- Deadlocks. Detect with deadlock counter and lock wait p99.
- Retry amplifies load. Detect with transactions started per committed transaction above 1.3.
## Alternatives
- Snapshot-based serializable level, built with db-postgres.
- Locking engine with repeatable read plus explicit locks, built with db-mysql.
- Deterministic transaction scheduler: none in tree.
