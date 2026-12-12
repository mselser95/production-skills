---
id: open-table-format-on-object-store
cite: paper:delta-lake
evidence: strong
thresholds: derived
decision: whether analytics tables live as files plus a transaction log on object storage, and how that log is committed, compacted and read
tools: db-clickhouse
related: oltp-vs-analytics-store, blob-and-object-storage
---
## When
Preconditions: Data is large, append-heavy, shared by several engines, stored as immutable files on an object store, and updated in batches, not rows; you know writers per table and commit rate. [own: batch writers on immutable files are what the format serves]
Scale: A log commit is one small object write, so tables committing above a few per second per table need a coordinator or batching. [own: each commit costs at least one object-store round trip of tens of ms] Numeric bar: over 1 commit per second per table. [own: one conditional write per second is a common object store pace]
## Choose
- Keep table state as an ordered log of add-file and remove-file actions kept beside the data files; a reader replays it to learn the files of a version. [cite: paper:delta-lake]
- Commit by writing the next numbered log entry atomically, using a put-if-absent primitive on the store, or a small external service where the store lacks one; a loser rereads and retries. [cite: paper:delta-lake]
- Periodically write a checkpoint of the replayed log so readers do not replay it from the start. [cite: paper:delta-lake]
- Compact small files and cluster data by the common filter column in a background job. [cite: paper:delta-lake]
- Serve BI and ML from one copy in an open file format instead of a lake and a warehouse that load each other. [cite: paper:lakehouse]
- Separate compute from the stored files so query clusters scale and stop independently of the data they read, as the interactive SQL engine did after moving to disaggregated storage. [cite: paper:dremel-2]
- Keep the object store as the system of record and a columnar engine as cache for hot tables. [own: it bounds the cost of the engine tier] [tools: db-clickhouse]
## Avoid
- Concurrent writers into a bare directory of files with no log. [cite: paper:delta-lake]
- Single-row updates at high rate through this layer. [own: each update rewrites a file and appends a log entry]
- Planning on cross-table atomic commits; the log covers one table. [cite: paper:delta-lake]
## Trade-offs
Open formats avoid lock-in and copies, and push metadata work to every reader; small files and long logs slow listing and planning.

Reversal trigger: Add a commit coordinator when a table commits more than 1 per second on average; return to a warehouse when commit conflicts exceed 5%. [own: one commit per second is a typical conditional-write throughput limit]

## Failure modes
- Log grows without checkpoints. Detect with log entries since last checkpoint.
- Commit conflict storms. Detect with retry count per commit.
- Orphan files after failed writers. Detect with a listing of files absent from the log.
## Alternatives
- Warehouse-style columnar store, db-clickhouse: wins when one engine reads everything.
- Relational store db-postgres: wins for small data with row updates.
