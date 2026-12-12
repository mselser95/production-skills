---
id: embedded-vs-server-relational-store
cite: paper:architecture-of-a-database-system
evidence: moderate
thresholds: derived
decision: whether the relational store runs inside the application process (file on local disk) or as a separate database server
tools: db-sqlite, db-postgres, db-mysql, db-sqlserver
related: single-node-before-distributed, durability-and-recovery, oltp-vs-analytics-store, leader-follower-read-consistency, atomic-file-update-and-fsync-discipline, local-first-client-data, licensed-vs-open-relational-engine
---
## When
Preconditions: You know the peak write transactions per second, how many hosts must write, the data size in GB, the disk's sync latency in ms, and the recovery point objective in seconds. [own: these five inputs feed the formulas below, so intake collects them]
Scale: With one sync per commit the ceiling is about 1000 / sync_ms commits per second (1 ms sync gives roughly 1000 per second); batching k statements per transaction multiplies that by up to k, and the relaxed sync mode removes the per-commit sync. [own: arithmetic, assumes one writer and one durable sync per commit]
## Choose
- Pick an embedded store (db-sqlite) when exactly one host owns the file and either a restore from the last off-host copy or the loss window of a log-shipping tool meets the recovery point objective. [own: the file has one writer host, so no cross-host protocol is needed] [tools: db-sqlite]
- Write-ahead-log mode lets readers and the single writer proceed together. The busy timeout is not a queue: a blocked writer retries by sleeping with backoff until the timeout and then fails with a busy error, and waiters are not served in order. Set it to the longest write wait your latency budget allows (the 5000 ms in the snippet is a ceiling), and keep p99 write transactions far below it. [own: a polling retry has no fairness, so the timeout bounds the wait and does not guarantee service] [tools: db-sqlite]
- Choose the sync setting from the loss budget: full sync loses no acknowledged commit on power loss; the relaxed mode in log mode syncs only at checkpoints, so recent commits can vanish while the file stays consistent. [own: follows from where the sync sits relative to the commit] [tools: db-sqlite]
- Recovery point options for an embedded file, from loosest to tightest: periodic snapshot (loss up to the interval), continuous shipping of the write-ahead log to another host or object storage by a separate tool (loss of seconds, no module yet), or a server with a standby. [own: each option shrinks the loss window and adds a moving part] [tools: db-sqlite]
- Move to a server (db-postgres) when more than one host must write, when the recovery point must be zero across a host loss, or when measured commits per second approach 1000 / sync_ms with batching already applied. [own: these are the points where one file and one writer stop being enough] [tools: db-postgres]
- Choose db-mysql over db-postgres only when the team already runs it with a tested replication and backup path; both give concurrent writers and a replication stream. [own: the choice is operational familiarity, not capability] [tools: db-mysql]
- Keep data access on portable SQL and a migration tool from day one, so the move is a connection change plus a copy whose duration is size divided by disk throughput (100 GB at 500 MB/s is about 200 s). [own: arithmetic on assumed sequential throughput] [tools: db-sqlite, db-postgres]
- Use the engine's online backup or a vacuum-into-copy, never a plain copy of a live file with its log beside it. [own: a plain copy can pair a main file with a log from another instant] [tools: db-sqlite]
```sh
sqlite3 app.db \
  -cmd "PRAGMA journal_mode=WAL" \
  -cmd "PRAGMA synchronous=FULL" \
  -cmd "PRAGMA busy_timeout=5000" \
  -cmd "PRAGMA foreign_keys=ON"
```
## Avoid
- Putting the file on a network share or a volume mounted by several hosts: the log index lives in shared memory of one host and locking elsewhere is unreliable. [own: the log index is local shared memory]
- Running several application replicas that each write a local copy and calling it replication: the copies diverge. [own: nothing orders or merges their writes]
- Choosing a server for a single-host tool whose write rate is a few per second and whose data fits in memory: you add a process, credentials, patching and a network hop for no capability you use. [own: the server's value is concurrency and replication, neither is needed]
- Running a release affected by the log-reset defect: the module's guidance is 3.51.3 or later (or the fixed maintenance releases), and the build used to try the snippet here reported 3.46.1, which is affected. [own: the defect needs two connections writing or checkpointing at once, so a single-connection design is less exposed, not immune]
## Trade-offs
The embedded store removes the network hop (microseconds per statement against roughly 0.2 to 1 ms inside a zone, so an N+1 loop of 50 statements costs 10 to 50 ms against a server) and the server's operations surface. It costs one writer at a time, no built-in standby, and a recovery story you assemble from snapshots or log shipping. The module's own guidance puts the comfortable size in the tens of gigabytes because backup and restore time grow linearly with size: your ceiling is the size you can restore inside your recovery time objective.
Reverse embedded to server when the share of request time spent waiting for the write lock exceeds what your latency budget allows, when the recovery point must be zero, or when a second host needs to write. Reverse server to embedded only for single-host, offline-first or one-file-per-tenant designs where the server idles.

Reversal trigger: Move to a server database when concurrent writers exceed 1 process, data passes 100 GB, or more than 1 application instance needs the same file. [own: a single file accepts one writer process at a time]

## Failure modes
- Writer contention: requests fail with a busy error. Detect with the busy-error counter and p99 of write-transaction duration; fix batching before raising the timeout.
- A reader or write transaction held open across a slow call blocks log checkpoints, so the log file grows (default checkpoint threshold is 1000 pages, 4 MB at 4 KiB pages; checked on 3.46.1). Detect with log file size alert at a few times that value.
- Disk loss on the one host with no off-host copy. Detect with the age of the newest off-host snapshot against the recovery point objective.
- Migration cut-over loses writes made during the copy. Detect by comparing row counts and a checksum per table; freeze writes for the final delta.
## Alternatives
- Server database with streaming replication and a standby, built with db-postgres; the module ships no replication topology, only the engine and its metrics.
- Server database, built with db-mysql (one MariaDB node, binary log on so a replica can be added; replicas, Galera and failover not shipped).
- Proprietary server database for a team already committed to that vendor's engine, built with db-sqlserver as a single node; its module ships the hermetic gate only (the live lane has never been run and is run by the owner), and the engine's licence terms, unlike db-postgres and db-mysql, must be accepted by the owner before any use.
- Document store when the data has no relational shape, built with db-mongo.
- Distributed SQL for multi-region write needs: none in tree.
