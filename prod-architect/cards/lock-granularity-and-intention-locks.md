---
id: lock-granularity-and-intention-locks
cite: paper:granularity-of-locks
evidence: strong
thresholds: derived
decision: at what level (row, page, table) a transaction should lock, and how coarse and fine locks coexist without scanning every row lock
tools: none
related: deadlock-avoidance-and-lock-ordering, serializable-implementation-choice, lost-update-prevention-choice, long-read-snapshot-and-vacuum-horizon
---
## When
Preconditions: A workload runs under lock-based concurrency control, and you can read the lock-wait time and the lock-memory use per transaction from the engine; some transactions touch a few rows by key, others scan or rewrite a large share of a table. [own: lock cost depends on rows touched per transaction]
Scale: A batch update touching 2000000 rows holding one lock each needs 2000000 lock entries; with a per-lock cost of 100 bytes that is 200 MB of lock memory. [own: 2000000 x 100 bytes = 200 MB, assuming 100 bytes per lock entry]
## Choose
- Lock at the finest level that keeps lock memory and lock-manager time small: row locks for short key lookups, a table or partition lock for a transaction that will read or write most of the table. [cite: paper:granularity-of-locks]
- Organise locks as a hierarchy and take intention modes (intention-shared, intention-exclusive, shared-with-intention-exclusive) on every ancestor before the real lock on a descendant, so a table-level request can be checked against one table entry and not against every row lock. [cite: paper:granularity-of-locks]
- Acquire locks from the root down and release them from the leaf up, so a coarse lock never sits above an unprotected fine one. [cite: paper:granularity-of-locks]
- When the structure is a graph, such as a table plus its indexes, require every parent path for a write lock and one parent path for a read lock. [cite: paper:granularity-of-locks]
- Run a bulk job that will touch most of a table with an explicit table lock in an off-peak window, instead of letting it grow row locks until the engine converts them. [own: an explicit lock fails fast while an automatic conversion blocks other sessions at an unpredictable moment]
- Where the engine escalates row locks to a table lock after a lock-count threshold, commit large writers in slices below that threshold (about 5000 locks per statement on one object in SQL Server) or set the table's escalation option deliberately. [own: the threshold is engine-fixed so slicing or the table option are the only levers; verify the figure on your version]
## Avoid
- Table locks for short key-addressed transactions on a shared table: every writer queues behind one lock. [own: a coarse lock serialises all writers on the table]
- One lock per row for a scan that will read most rows anyway: lock-manager memory and time grow with row count and add nothing a table lock would not give. [cite: paper:granularity-of-locks]
## Trade-offs
Fine locks raise concurrency and cost lock memory and lock-manager time; coarse locks are cheap and block everyone else. Intention modes make mixed granularity cheap to check, at the price of extra lock requests per transaction. Reverse towards coarse locks when lock memory or lock-manager CPU is the bottleneck, and towards fine when lock waits on a table lock exceed the work the transaction does.

Reversal trigger: Coarsen locks when a transaction takes over 1000 row locks, and refine them when lock waits exceed 5% of transaction time. [own: 1000 row locks cost more bookkeeping than one table lock]

## Failure modes
- Escalation blocks unrelated sessions. Detect with the count of table-level lock waits and the lock-escalation event counter of the engine.
- Lock memory exhausted by a bulk writer. Detect with lock memory per session and the longest-running writer's lock count.
- Deadlocks between a coarse and a fine requester. Detect with the deadlock counter split by lock level.
## Alternatives
- Snapshot-based reads in db-postgres avoid read locks entirely, leaving granularity to writers.
- Intention locks as implemented by the storage engine of db-mysql.
- Escalating lock manager of db-sqlserver, none in tree for application-level hierarchical locks.
