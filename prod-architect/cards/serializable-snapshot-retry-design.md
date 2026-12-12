---
id: serializable-snapshot-retry-design
cite: paper:ssi-postgresql
evidence: strong
thresholds: derived
decision: how to run a snapshot-based database at the serializable level: what the application must do about aborts, read-only work and memory
tools: db-postgres
related: isolation-level-choice, serializable-implementation-choice, transaction-unit-and-savepoints, lost-update-prevention-choice, phantom-and-overlap-constraint-choice, long-read-snapshot-and-vacuum-horizon, incremental-processing-with-notifications
---
## When
Preconditions: The application has invariants that span several rows (a constraint no single-row check enforces) and runs on an engine that implements serializable on top of snapshot isolation; you can wrap the transaction in a retry. [own: both facts are checkable in code and engine docs]
Scale: Contention is moderate: conflict aborts stay under a few percent of transactions; above that the workload needs a data-model change, not more retries. [own: planning threshold, assuming single-digit percent is tolerable] Numeric bar: aborts under 3%. [own: three percent aborts still retry cheaply]
## Choose
- Run the invariant-bearing paths at serializable and retry the whole transaction on a serialization failure (SQLSTATE 40001), with the same input and a fresh snapshot. [cite: paper:ssi-postgresql] [tools: db-postgres]
- Declare read-only transactions as such; the engine can then give a long report a snapshot that cannot be part of a conflict, so it is never aborted, and the deferrable form waits for such a snapshot. [cite: paper:ssi-postgresql] [tools: db-postgres]
- Expect false positives: the engine aborts on a dangerous pattern of two read-write dependencies in a row, and some of those transactions would have been safe. [cite: paper:ssi-postgresql]
- Make reads selective with an index so the tracked read footprint is a few rows, not a table scan; a scan without an index can be tracked at coarse granularity and conflicts with more writers. [cite: paper:ssi-postgresql]
- Keep transactions short; the engine must retain conflict information for committed transactions that overlap a still-open one. [cite: paper:ssi-postgresql]
- Prefer snapshot-based serializable over lock-based serializable when reads dominate: readers do not block writers and writers do not block readers, and only a transaction with both an incoming and an outgoing read-write dependency among concurrent ones is aborted. [cite: paper:serializable-snapshot-isolation]
## Avoid
- Retrying without a bound and without backoff: under contention every retry meets the same writers and the abort rate grows. [own: retry load adds to the contention that caused the abort]
- A long-lived serializable transaction mixed into an OLTP workload, which holds back cleanup of conflict state. [cite: paper:ssi-postgresql]
## Trade-offs
Serializable removes a class of anomalies from application code at the cost of aborts, a retry loop and extra memory for conflict tracking; row locks (select for update) cost no aborts but must be placed by hand on every path. Reverse to explicit locks when one hot invariant is the only multi-row rule and its row set is known.

Reversal trigger: Change the data model when conflict aborts exceed 3% of transactions; retry up to 3 times with jitter first. [own: three percent aborts is retried cheaply, above it wastes work]

## Failure modes
- Abort rate climbs after a deploy that widened a query. Detect with serialization-failure count per second by statement.
- Conflict-tracking memory exhausted. Detect with the lock-table usage and out-of-shared-memory errors.
## Alternatives
- Repeatable read plus explicit row locks, built with db-postgres.
- Optimistic version column checked at write time, built with db-postgres.
- Serializable by actual serial execution on one thread, built with db-sqlite for a single-writer service.
