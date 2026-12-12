---
id: durability-and-recovery
cite: paper:aries
evidence: strong
thresholds: derived
decision: what durability a service promises, how it is configured, and how fast it can be restored
tools: db-postgres, infra-kubernetes
related: btree-vs-lsm, idempotency-and-retries, atomic-file-update-and-fsync-discipline, blob-and-object-storage, embedded-vs-server-relational-store, leader-failover-and-sync-replication, lsm-compaction-and-cleaning-budget, online-schema-change, reliability-and-fault-tolerance-budgeting, shared-storage-replicas-for-relational-primary, transaction-unit-and-savepoints, crash-only-design, replica-apply-capacity-and-lag-ceiling, warm-blob-tiering-by-temperature, disaster-recovery-and-backup-policy
---
## When
Preconditions: You have a written recovery point objective and recovery time objective in minutes, and know whether losing the last acknowledged writes on node loss is acceptable. [own: both objectives are our required inputs]
Scale: Restore time is data size over restore bandwidth; 1 TB at 200 MB per second is about 1.5 hours before log replay. [own: simple arithmetic on an assumed bandwidth]
## Choose
- Treat every stop as a crash and every start as a recovery, so the recovery path runs on each deploy rather than only during incidents. [cite: paper:crash-only-software]
- Log every change before applying it and flush the log at commit, so recovery redoes committed work and undoes the rest. [cite: paper:aries] [tools: db-postgres]
- For a zero recovery point across node loss, name a synchronous standby; without one, the commit setting only guarantees a local flush. [own: engine behaviour known from its documentation] [tools: db-postgres]
- Archive the log with a working archive command or a backup tool, and monitor it, since archiving enabled with no working command fills the disk. Keep full-page writes and data checksums on. [own: engine behaviour known from its documentation] [tools: db-postgres]
- If the application writes its own files, flush the file and then its directory, and test the order; filesystems differ in what survives a crash. [cite: paper:all-file-systems-not]
- Inject faults into error-handling code: the study found that many severe outages come from handlers that were never exercised. [cite: paper:simple-testing-can-prevent]
- Treat logging and locking as real costs when sizing, but measure before weakening durability. [own: our reading of the overhead breakdown] [cite: paper:oltp-through-looking-glass]
- Count replicas as availability, not backup; keep base backups plus archived log for point-in-time restore and rehearse restores. Reverse to a faster restore path when the drill exceeds the objective. [own: operating practice from past incidents] [tools: db-postgres, infra-kubernetes]
```ini
synchronous_commit = on
synchronous_standby_names = 'ANY 1 (standby_a, standby_b)'
full_page_writes = on
archive_mode = on
archive_command = 'backup-archive %p %f'
```
## Avoid
- Turning off flush guarantees on data you cannot rebuild. [own: risk rule from operating practice]
- Retrying a failed flush and trusting the retry: it can report success after the data was dropped, so treat the first failure as fatal. [own: known incident class, not from a listed source]
- Never restoring a backup until the incident. [own: untested backups fail in practice]
## Trade-offs
A stronger flush policy adds device-flush latency to every commit; group commit and faster storage win it back. Synchronous standbys add network latency and can stall writes if all are down.

Reversal trigger: Relax synchronous flushing when a lost-write window of up to 1 s is accepted, the window Redis states for fsync every second [cite: doc:redis-persistence-appendfsync §How durable is the append only file] or the 3 times wal_writer_delay that PostgreSQL bounds an asynchronous commit by [cite: doc:postgres-async-commit §Asynchronous Commit], and p99 write latency is more than 3 times the flush time; tighten it when restore exceeds the recovery time objective. [own: assumed the owner signs off on losing one second of acknowledged writes and that 3 times the flush time repays that risk; compare p99 write cost with and without synchronous flush on production hardware]

## Failure modes
- Backup does not restore. Detect it with a scheduled restore drill alarming when it exceeds the objective.
- Archive gap or full disk. Detect it with archive lag above 5 minutes and free disk below 20 percent. [own: thresholds are our heuristics]
- Acknowledged writes lost on failover. Detect it with a kill test of the primary in pre-production.
## Alternatives
- Volume snapshots on the cluster, in infra-kubernetes.
- Streaming replicas for failover only, a PostgreSQL technique (the db-postgres module ships one server and no replication topology).
- Document-store journal and backups, in db-mongo.
