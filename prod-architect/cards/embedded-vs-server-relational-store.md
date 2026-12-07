---
id: embedded-vs-server-relational-store
cite: ddia2:ch01
edition: 2e
evidence: moderate
thresholds: derived
decision: whether the relational store runs inside the application process (file on local disk) or as a separate database server
tools: db-sqlite, db-postgres, db-mysql
related: single-node-before-distributed, durability-and-recovery, oltp-vs-analytics-store, leader-follower-read-consistency
---
## When
Preconditions: You know the peak write transactions per second, the number of distinct processes or hosts that must write, the data size in GB, and the recovery point objective in seconds. [own: these four inputs decide the card, we ask for them at intake]
Scale: The embedded store fits while writes come from one host, sustained commits stay under about 1000 per second with a durable sync, and data stays under roughly 100 GB. [own: planning figures for a single SSD-backed node, re-measure on your hardware]
## Choose
- Pick an embedded store (db-sqlite) when exactly one host owns the file, the app is the only writer process family, and a restore from the last snapshot is an acceptable failure story. [own: single-owner condition is our checklist item] [tools: db-sqlite]
- Run it in write-ahead-log mode with a busy timeout of 5000 ms, so readers do not block the single writer and a contended writer waits instead of failing at once. [own: busy timeout value is a starting figure] [tools: db-sqlite]
- Choose a durable sync setting by loss budget: full sync loses no committed transaction on power loss, the relaxed mode may lose the last few commits but never corrupts the file. [own: maps the setting to the recovery point objective] [tools: db-sqlite]
- Move to a server (db-postgres) when more than one host must write, when you need a hot standby with failover under 60 seconds, or when sustained commits exceed about 1000 per second. [own: the three triggers are our switch conditions] [tools: db-postgres]
- Choose db-mysql over db-postgres only when the team already runs it with a tested replication and backup path; the server-side decision is about operational fit, not features. [own: operational-fit heuristic, a judgement call of this card] [tools: db-mysql]
- Keep the data-access layer on portable SQL and a migration tool from day one, so the move between the two is a connection change plus a data copy. [own: migration-path rule, a judgement call of this card] [tools: db-sqlite, db-postgres]
- Backups of the embedded file use the engine's online backup or a vacuum-into-copy, never a file copy of a live database with a log beside it. [own: copy of a live file races the log] [tools: db-sqlite]
```sh
sqlite3 app.db \
  -cmd "PRAGMA journal_mode=WAL" \
  -cmd "PRAGMA synchronous=FULL" \
  -cmd "PRAGMA busy_timeout=5000" \
  -cmd "PRAGMA foreign_keys=ON"
```
## Avoid
- Putting the file on a network share or a shared volume mounted by several hosts: file locking is not reliable there. [own: well known operational hazard of file-based stores]
- Running several application replicas that each write their own local copy and calling it replication. [own: this is divergence, not replication]
- Choosing the server by default for a single-host tool with under 10 writes per second: it adds a process, credentials, patching and a network hop for nothing. [own: operational surface cost of a server]
## Trade-offs
The embedded store removes the network hop (reads in microseconds), the server process and its credentials; it costs one writer at a time, no built-in standby, and a restore story that depends on you shipping the log or snapshots off the host. A server costs a network round trip per statement (0.2 to 1 ms in one zone) and an operations surface, and buys concurrent writers, replicas and point-in-time recovery.
Reverse (embedded to server) when write lock waits exceed 5% of request time, when the recovery point objective drops below the snapshot interval, or when a second host needs to write. Reverse (server to embedded) only for single-host, offline-first or per-tenant-file designs where the server is idle most of the day.
## Failure modes
- Writer contention: requests time out with a busy error. Detect with the busy-error counter and the p99 of write transaction duration; raise batching before raising the timeout.
- Write transaction held open across a slow call: the log grows without bound. Detect with log file size alert at 10 times its steady value.
- Disk loss on the single host with no off-host copy. Detect with the age of the newest off-host snapshot, alert when it exceeds the recovery point objective.
- Migration cut-over loses writes made during the copy. Detect by comparing row counts and a checksum per table before the switch; freeze writes during the final delta.
## Alternatives
- Server database with streaming replication and a standby, built with db-postgres.
- Server database with asynchronous replicas and a binary log, built with db-mysql.
- Document store when the data has no relational shape, built with db-mongo.
- Distributed SQL for multi-region write needs: none in tree.
