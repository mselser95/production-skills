# MongoDB runbook

Every alert in `alerts/mongo.rules.yml` links to the heading of the same name below. Connect with
`mongosh --tls --tlsCAFile <ca> --host <host> -u <user>` and a password read from the secret file, never argv on a shared host.

## MongoDown
The exporter cannot reach `mongod` (`mongodb_up == 0`). Check `docker compose ps`, `docker logs <mongo>`; typical causes: keyFile
permissions (must be 0400, owned by the mongod user), a TLS certificate whose SAN lacks the host name, a full disk, an OOM kill.
Data is on the `mongo-data` volume: never delete it to "fix" a start failure.

## MongoExporterAbsent
No `mongodb_up` series at all: the exporter is dead or unscraped. `mongodb_up == 0` cannot fire then. Check the exporter container,
its `secrets/exporter.env` (monitor user and password) and the Prometheus scrape config.

## MongoNoPrimary
No member reports state 1 (PRIMARY) for 1 minute: writes fail. `rs.status()` as root. A 3-member set needs 2 healthy members for an
election (electionTimeoutMillis 10 s); if a majority is lost, restore members before forcing `rs.reconfig(..., {force: true})`,
which can roll back acknowledged writes.

## MongoMemberNotHealthy
A member is not PRIMARY or SECONDARY (STARTUP, RECOVERING, DOWN, ROLLBACK...). Read `rs.status().members[].stateStr` and the member log.
A member stuck in RECOVERING after a long outage fell off the oplog: resync it (empty its dbPath, let initial sync run).

## MongoReplicationLag
A secondary is more than 10 s behind for 5 minutes (TUNABLE). Majority writes slow down with it. Check network, disk and load on the
secondary; compare with the oplog window (`rs.printReplicationInfo()`): if lag approaches the window the member will need a resync.

## MongoConnectionsHigh
More than 80 % of the connection limit is used. Look for clients creating a client per request (`db.currentOp(true)`,
`db.serverStatus().connections`); fix the client (one long-lived client per process, `maxPoolSize` sized, see `CLIENT.md`).

## MongoCacheFull
The WiredTiger cache is above 95 % of its maximum for 15 minutes: evictions are throttling. Check the working set and indexes
(the explain gate exists to catch COLLSCANs), then raise `storage.wiredTiger.engineConfig.cacheSizeGB` together with the memory limit.

## MongoBackupStale
`mongo_backup_last_success_timestamp_seconds` is older than 25 hours. Run `docker compose run --rm --no-deps mongo-backup backup <id>` (user
`backup`, built-in `backup` role) and read its output; the file `backup_last_success.prom` is written only after the dump exited 0. Run the
restore drill below on a schedule, an untested backup is not a backup. Copy `./backups` off the host.

## MongoBackupMetricAbsent
The collector has never seen `backup_last_success.prom`: no backup ever ran, or the operator's textfile collector does not read the backup directory.

## Profiler and slow operations
`mongod.conf` ships `operationProfiling.mode: slowOp` with `slowOpThresholdMs: 100`: operations slower than 100 ms are written to the log
and to `system.profile` of their database. Reading `system.profile` needs `find` on it; MongoDB documents that action for `dbAdmin` and
`clusterMonitor`, which the module's `monitor` user holds. UNVERIFIED until `make test` (mongo-live.sh) proves it against this image.
Reads are capped server-side by `defaultMaxTimeMS` (30000 ms, `bootstrap/15-limits.js`); a longer read passes its own `maxTimeMS`; only `backup` (role `backupNoLimit`, action `bypassDefaultMaxTimeMS`) is exempt.

## Backup and restore
The database tools take `--ssl` / `--sslCAFile` (not `--tls`). Logical backup, consistent to the end of the dump on a replica set, small deployments, no point-in-time recovery:

```
mongodump --ssl --sslCAFile <ca> --uri "$(cat /secure/backup-uri)" --oplog --archive=/backup/dump.gz --gzip
mongorestore --ssl --sslCAFile <ca> --uri "$(cat /secure/restore-uri)" --oplogReplay --gzip --archive=/backup/dump.gz
```

Keep the URI (it holds the password) in a file or secret, never on a shell history line. A backup is proven only by a restore into a
scratch instance: compare document counts and `getCollectionInfos` validators. Production: volume snapshots (journal on the same
volume; `db.fsyncLock()` before a snapshot if the volume manager is not atomic) and Percona Backup for MongoDB or a managed
service for PITR: none of that is provable locally.
