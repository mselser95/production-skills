---
id: long-read-snapshot-and-vacuum-horizon
cite: paper:ssi-postgresql
evidence: moderate
thresholds: derived
decision: how to run long reports, backups and migrations that need a consistent view without bloating the primary
tools: db-postgres
related: htap-replica-for-analytics, snapshot-isolation-anomaly-handling, serializable-snapshot-retry-design, online-schema-change, leader-follower-read-consistency, lock-granularity-and-intention-locks
---
## When
Preconditions: A reader needs a consistent view of data for minutes or hours, the engine keeps old row versions for the oldest open snapshot, and you can see the age of the oldest open transaction and the dead-row count per table. [own: the oldest snapshot pins cleanup]
Scale: A 2-hour snapshot on a table with 500 updates per second keeps about 500 x 7200 = 3.6 million dead versions from being cleaned. [own: 500 updates/s x 7200 s]
## Choose
- Send long reads to a replica or a dedicated reporting copy and keep the primary's snapshots short, since cleanup on the primary stops at its oldest snapshot. [own: the cost of a long snapshot lands on write tables] [tools: db-postgres]
- Where the reader must run on the primary and must be serializable, mark it read-only and deferrable so it waits for a safe snapshot and then never aborts or blocks writers; it still pins the vacuum horizon for its whole run, so it does not remove the bloat cost. [cite: paper:ssi-postgresql] [tools: db-postgres]
- For a consistent dump, export one snapshot and let several workers read at it in parallel, so the dump finishes faster than a single long reader. [own: parallel readers shorten the pinned window] [tools: db-postgres]
- On a replica, a long query may conflict with replayed cleanup; the choices are cancel the query, delay replay (set the delay limit explicitly), or turn on standby feedback, which moves the bloat back to the primary and so defeats the offload. [own: the trade is query failure, replica lag, or primary bloat] [tools: db-postgres]
- Set the idle-in-transaction session timeout (and, on PostgreSQL 17 or later, the transaction timeout) and alert on maximum transaction age, so a forgotten session cannot pin cleanup for days; a statement timeout alone does not end an idle session. [own: a forgotten session is the usual cause of bloat] [tools: db-postgres]
## Avoid
- Running the nightly export in one transaction on the primary during peak writes. [own: dead versions accumulate for the whole run]
- Disabling cleanup to protect a long reader. [own: tables then grow until the disk fills]
## Trade-offs
A replica removes primary bloat and adds lag and conflict handling. A deferrable read gives a safe snapshot at the price of a wait. Reverse to a purpose-built analytical store when reports exceed an hour regularly or touch most of a large table; see htap-replica-for-analytics.

Reversal trigger: Move long reads to a replica when a snapshot older than 10 minutes keeps dead rows above 20% of a table; cap query time at that age. [own: 10 minutes of old snapshot keeps bloat from compounding]

## Failure modes
- Table and index bloat. Detect with dead-tuple ratio per table and oldest snapshot age.
- Replica query cancelled by replay conflict, or primary bloat after enabling standby feedback. Detect with the replica's conflict counters and dead-tuple ratio on the primary.
- Disk growth on the primary during a dump. Detect with free-space trend and oldest transaction age alerts.
## Alternatives
- Export at a point in time from a physical backup restored to a scratch host built on db-postgres.
- Read-only column store on db-clickhouse fed by change capture, taking long scans off the primary.
