---
id: disaster-recovery-and-backup-policy
cite: paper:designing-deploying-internet-scale-services
evidence: moderate
thresholds: derived
decision: which recovery point and recovery time a data store is promised after losing a disk, a node or a whole site, and which backup, copy-off-site and restore-drill policy delivers it
tools: db-postgres, db-mongo, db-sqlserver, db-clickhouse, db-opensearch
related: durability-and-recovery, leader-failover-and-sync-replication, multi-region-write-topology, cell-based-blast-radius, audit-trail-privacy-and-erasure, managed-vs-self-hosted-data-system
---
## When
Preconditions: You have a written recovery point objective (most data loss tolerated, in minutes) and recovery time objective (longest outage tolerated), the data size and growth, the restore bandwidth you have measured, and the list of failures that must be survived (disk, node, site, operator error, corruption). [own: replicas answer node loss and do nothing about a bad delete, so the failure list picks the mechanism]
Scale: Restore time is size over restore bandwidth plus log replay: 2 TB at 250 MB per second is 8000 s, about 2.2 hours; a daily dump alone means a recovery point of up to 24 hours. [own: 2000000 / 250 = 8000 s, assuming sustained bandwidth]
## Choose
- Derive the policy from the objectives: a recovery point of N minutes needs a backup or log-shipping interval below N, and a recovery time of T needs a measured restore under T with margin. [own: both are arithmetic on interval and bandwidth, not a vendor claim]
- Treat replication as availability and backups as the answer to deletion and corruption; keep both, since a replica copies the bad delete within its lag. [cite: paper:designing-deploying-internet-scale-services]
- Take logical or physical backups with a role that can only read, verify each archive before stamping success, and export a last-success timestamp. [own: an unverified archive is a hope, not a backup] [tools: db-postgres, db-mongo]
- Alert on backup age at the interval plus one hour (25 hours for a daily job), and on the absence of the metric itself. [own: 24 + 1 = 25 h, the figure the Mongo module's stale-backup alert uses] [tools: db-mongo]
- Copy every backup off the failure domain you are protecting against (another disk, host, account, region); a backup on the database's own disk survives nothing that kills the disk. [own: the modules write to the local disk and leave the copy to the operator]
- Rehearse restores into a separate name and compare row counts and a checksum, at least once per quarter and after any schema or version change. [own: a drill is the only measurement of restore time] [tools: db-clickhouse, db-opensearch, db-sqlserver]
- Decide retention against erasure duties: a backup that keeps deleted personal data for 90 days defers erasure by 90 days. [own: see audit-trail-privacy-and-erasure for the erasure side]
## Avoid
- Counting a restore time from the backup's size on disk without measuring decompression, index rebuild and log replay. [own: restore cost is dominated by the slowest of those steps]
- Backups taken by the application's own credentials or into a volume the application can write, where a bug or an intruder deletes both. [own: separation of the writer and the backup copy is the point]
- A disaster plan that names a second region without a tested failover and a stated recovery point for asynchronous copies. [cite: paper:designing-deploying-internet-scale-services]
## Trade-offs
Tighter objectives cost standing infrastructure (log shipping, a warm second site) and operations; looser ones cost data and hours. Move from daily dumps to continuous log archiving the first time the business states a recovery point under the dump interval.

Reversal trigger: Tighten the recovery point when restore drills show real loss above the stated objective, for example 5 minutes; change policy when a drill restore takes more than 50% over the stated recovery time. [own: a restore beating its objective by half proves the plan realistic]

## Failure modes
- Backups running and unusable: detect with the drill's checksum comparison failing, run on a schedule and alarmed.
- The backup job silently stopped: detect with the last-success age against the interval plus one hour, and with the metric going absent.
- Restore slower than the objective: detect by the measured drill duration against the recovery time, tracked as a trend.
## Alternatives
- Logical dump with verification, built with db-postgres: its job writes to the local disk and shipping archives off-host and pruning are left to the operator; it offers no point-in-time recovery.
- Dump with the replication log, built with db-mongo (mongodump with the oplog); scheduling and off-host copying are the operator's.
- Backup file with checksum and a restore under another name, built with db-sqlserver; its README calls this a smoke test, not disaster recovery, because the file shares the disk.
- Backup into a declared disk and a restore drill, built with db-clickhouse; snapshot repository with a restore-beside drill, built with db-opensearch.
- Managed point-in-time recovery of a key-value service: db-dynamodb only states the contract (the setting must be on and alarmed in the service's infrastructure code); the emulator cannot show it.
