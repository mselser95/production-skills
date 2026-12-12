---
id: deadlock-avoidance-and-lock-ordering
cite: paper:oltp-through-looking-glass
evidence: anecdotal
thresholds: derived
decision: how to keep transactions that take several locks from deadlocking, and what to do when one still does
tools: db-postgres, db-mysql, db-sqlserver
related: isolation-level-choice, serializable-implementation-choice, transaction-unit-and-savepoints, queue-in-the-database, lock-granularity-and-intention-locks
---
## When
Preconditions: A transaction touches more than one row or table with row locks, and you can list the order in which each code path takes its locks and read the engine's deadlock counter. [own: the order per path is the thing to audit]
Scale: With 2 paths locking the same 2 rows in opposite order, deadlock probability scales with the product of their rates and the lock hold time; shrinking hold time from 100 ms to 10 ms cuts the exposure about tenfold. [own: 100 ms / 10 ms = 10 times shorter overlap window]
## Choose
- Fix one global lock order (by table, then by primary key ascending) and have every path follow it, including batch jobs and admin scripts. [own: a cycle needs two orders, so one order removes cycles]
- When a path must lock many rows, sort the keys first and lock them in that order in one statement where the engine allows. [own: the sort gives the same order in every path] [tools: db-postgres, db-mysql]
- Keep lock hold time short: no network call, no user wait, no external API between the first lock and the commit. [own: every lock is held for the duration of anything done in between]
- Account for locking and latching as a measurable share of engine work, so a design that leans on many lock waits pays twice. [cite: paper:oltp-through-looking-glass]
- Treat a deadlock victim as a normal outcome: the transaction aborts, and the caller retries it a bounded number of times with jitter. [own: engines resolve deadlocks by aborting one side, so retry is the contract] [tools: db-postgres, db-mysql]
- Set an explicit lock wait timeout on interactive paths so a stuck holder surfaces as an error in seconds, well below the engine default for long batch work. InnoDB's wait timeout rolls back only the waiting statement by default, so the caller must roll back the whole transaction itself. [own: the default wait can exceed any user-facing deadline; confirm the rollback scope in the engine docs] [tools: db-mysql]
- Where the queue pattern fits, claim work with a skip-locked read so workers never wait on each other. [own: skipping removes the wait edge] [tools: db-postgres]
- Expect more deadlocks and a wider latency spread at lock-based serializable than at read committed, since reads also take locks and one slow transaction queues the rest; each victim repeats its whole work on retry, so shorten transactions before raising the retry cap. [cite: ddia1:ch07]
- An engine that avoids locks has no lock waits and no deadlocks, but turns conflict into aborts: a second writer of a row version aborts at once, and a reader whose reads changed aborts at validation; plan the same capped retry with jitter as for a deadlock victim. [cite: paper:hekaton-memory-optimized-oltp]
- Where conflicts are rare, run a transaction in three phases (read and compute privately, validate against transactions that committed meanwhile, write only if valid): it holds no locks while reading, so it cannot deadlock, and its cost is a restart of the whole transaction when validation fails, which makes it a poor fit for a few hot rows. [cite: paper:optimistic-methods-concurrency-control]

## Avoid
- Upgrading from a shared to an exclusive lock inside one transaction. [own: two holders of shared both wait for the other to release]
- Retrying a deadlock victim forever without a cap or backoff. [own: unbounded retry turns one cycle into a storm]
## Trade-offs
A strict order costs design discipline and breaks when a new path ignores it. Short holds cost more round trips if you split work. Reverse the approach when deadlock counts stay above a few per hour after ordering: shrink the transaction or partition the contended rows.

Reversal trigger: Move from lock ordering to retry-on-deadlock when deadlocks stay under 1 per 10000 transactions and ordering rules add review cost; add ordering when they exceed that. [own: one deadlock per 10000 transactions retries cheaply]

## Failure modes
- Rising deadlock count. Detect with the engine deadlock counter and the lock-wait gauge.
- Retries mask a hot row. Detect with retry count per endpoint beside p99 latency.
- Idle open transaction holding locks. Detect with sessions idle in a transaction for longer than a few seconds.
## Alternatives
- Optimistic version checks with no locks, built on db-postgres; see lost-update-prevention-choice.
- Single-writer queue on broker-kafka per entity, none in tree for the ordering logic itself.
- Client retry policy against SQL Server, built with db-sqlserver: its client guidance retries transient errors including deadlock victim 1205 and a timeout, and never retries a write that cannot be proved not to have committed; the server enforces no statement or lock timeout by default (the session's own LOCK_TIMEOUT is a client choice), so a bounded wait is set by the caller.
