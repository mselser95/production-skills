# Database runbook

One section per alert in `alerts/postgres.rules.yml`; the heading is the anchor the
alert's `runbook` annotation points at (`parity-check.sh` fails a missing one).
Run SQL as a human operator through the container's unix socket, never as the
monitoring role. Start the stack from `db/` with
`docker compose -f compose.yml -f compose.observability.yml up -d` and keep no `.env` file there: compose loads it on its own
and substitutes `${VAR}` from it, so a stray `.env` can re-point the exporter's connection
(`parity-check.sh` refuses one). A bare `docker compose up` there reads `compose.yml` alone and never starts the
exporter; leave no `compose.override.yml` (or `docker-compose*.yml`, `compose.yaml`) beside it either: compose
merges those on its own, and `parity-check.sh` refuses them.
The only compose files allowed in `db/` are `compose.yml`, `compose.timescale.yml` and `compose.observability.yml`;
`parity-check.sh` refuses any other compose-named file there and any documented command that names one.

## PostgresDown

The exporter cannot log in or the server is not answering, so every other alert is blind too. First: `docker compose ps` and `docker compose logs --tail 50 db exporter` to see whether the server is up and what the exporter says. Second: a login as the monitoring role over TLS (`psql -h 127.0.0.1 -U app_monitor -d app -c 'select 1'` inside the db container) to tell a dead server from a wrong password or an expired certificate. Third: disk space on the data volume and the server log's last lines for a crash or a failed recovery.

## PostgresExporterAbsent

Prometheus has no `pg_up` series at all, which is different from `pg_up == 0`: the exporter is not running or not reachable, so `PostgresDown` and every other alert cannot fire. First: `docker compose ps exporter` and `docker compose logs --tail 50 exporter` (a crash loop, an exporter that cannot start). Second: whether Prometheus can reach `exporter:9187` on the compose network, and whether its scrape job still names this target. Third: the exporter's healthcheck and that its `db` dependency is healthy.

TUNABLE (like the thresholds): the alert expression is `absent(pg_up)` with no `job` matcher, because this module ships no Prometheus scrape config and the job label is yours to choose. In a Prometheus that scrapes several exporters, scope it with your job label, `absent(pg_up{job="<your job>"})`, or another exporter's `pg_up` hides a dead one.

## PostgresExporterCollectorFailing

One collector fails on every scrape and, since exporter 0.21.0, all of its metrics are dropped, so alerts that use them cannot fire. First: which one, from `pg_scrape_collector_success == 0` (the `collector` label). Second: the exporter log for that collector's error, usually `permission denied` (was `pg_monitor` revoked from `app_monitor`?) or a missing extension (`pg_stat_statements` not created in the `app` database). Third: compare with `scripts/db-scrape-test.sh`, which fails on exactly this.

## PostgresTooManyConnections

More than 80% of `max_connections` are taken. First: who holds them, `select usename, state, count(*) from pg_stat_activity group by 1, 2 order by 3 desc`. Second: whether sessions are idle or `idle in transaction` (a leaking pool or a stuck client) rather than genuinely busy. Third: the application pool sizes against `max_connections`; raise the limit or add a pooler only after the leak is ruled out.

## No replication-lag alert (on purpose)

This module has one server and no standby (`pg_hba.conf` rejects replication, every role is `NOREPLICATION`), so an alert on `pg_replication_lag_seconds` could never fire. When a standby exists, add `PostgresReplicationLagHigh` back together with its metric in `required-metrics.txt`, a firing and a quiet case, and this section's replacement: the first check is `select client_addr, state, replay_lag from pg_stat_replication` on the primary.

## PostgresXidWraparoundApproaching

The oldest unfrozen transaction id is past twice `autovacuum_freeze_max_age`, so autovacuum has not been freezing. First: `select datname, age(datfrozenxid) from pg_database order by 2 desc` and `select relname, age(relfrozenxid) from pg_class where relkind = 'r' order by 2 desc limit 10`. Second: whether autovacuum is running and what blocks it (long transactions, abandoned prepared transactions, replication slots holding the xmin horizon). Third: run a manual `VACUUM (FREEZE, VERBOSE)` on the oldest table during a quiet period.

## PostgresXidWraparoundCritical

The database is close to the point where PostgreSQL refuses writes to protect itself. Treat it as an incident now. First: the same two queries as the warning, to find the oldest table. Second: remove what holds the horizon back (terminate the long transaction, drop a dead slot, roll back an abandoned prepared transaction). Third: `VACUUM (FREEZE)` that table immediately; do not restart the server, a restart does not help.

## PostgresDeadTuplesHigh

A table is more than 20% dead tuples for half an hour: autovacuum is not keeping up or is blocked. First: `select relname, n_dead_tup, last_autovacuum, autovacuum_count from pg_stat_user_tables order by n_dead_tup desc limit 10`. Second: whether a long transaction or an old replication slot prevents cleanup (the xid horizon), and the autovacuum log lines (`log_autovacuum_min_duration`). Third: per-table `autovacuum_vacuum_scale_factor` and cost settings; a manual `VACUUM (VERBOSE)` shows what it cannot remove.

## PostgresLongRunningTransaction

A transaction has been open for more than five minutes; it holds back vacuum and may hold locks. A running backup (`pg_dump` as `app_backup`, one long read-only transaction) fires this alert by design, and the exporter series carries no user, so the alert cannot exclude it: look at the `usename` in the first query below before acting. First: `select pid, usename, state, now() - xact_start as age, left(query, 80) from pg_stat_activity where xact_start is not null order by xact_start limit 5`. Second: whether it is `idle in transaction` (an application that never committed) or genuinely working. Third: contact the owner, then `pg_cancel_backend(pid)` and, only if that fails, `pg_terminate_backend(pid)`.

## PostgresDeadlocks

The server detected and broke at least one deadlock in the last 15 minutes. First: the server log around the event; `deadlock detected` lists both statements and the processes. Second: which two code paths lock the same rows in opposite order. Third: fix the ordering in the application (lock in a consistent order, shorten the transaction); `deadlock_timeout` is not the fix.

## PostgresCheckpointsRequested

Most checkpoints are forced by WAL volume instead of the timer, which means writes outrun `max_wal_size`. First: `select num_timed, num_requested, write_time, sync_time from pg_stat_checkpointer` and the `log_checkpoints` lines. Second: whether a bulk load or a migration is running (expected, then ignore) or the steady write rate grew. Third: raise `max_wal_size` (and check the disk can hold it); see also `PostgresWalDirectoryLarge`.

## PostgresTempFilesSustained

Queries have been spilling sorts or hashes to temporary files for 15 minutes. First: `select query, temp_blks_written from pg_stat_statements order by temp_blks_written desc limit 5` and the `log_temp_files` lines naming the statements. Second: whether those queries are missing an index or select far more rows than they need. Third: raise `work_mem` for that role only, not globally. TUNABLE: the alert's floor (`rate > 1e4` bytes per second, about 10 KB/s) should sit just above the temp-file rate of the normal workload, read from `rate(pg_stat_database_temp_bytes[15m])` over a quiet week.

## PostgresWalDirectoryLarge

The `pg_wal` directory is larger than 4 GB. First: `select slot_name, active, pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn)) from pg_replication_slots`; an inactive slot retains WAL forever. Second: the archive status if archiving is on (`select * from pg_stat_archiver`), a failing `archive_command` also retains segments. Third: `max_wal_size` and `wal_keep_size` against the volume; drop a dead slot only after confirming its consumer is gone. TUNABLE: the 4 GB threshold (`pg_wal_size_bytes > 4e9`) should be about 1.5 to 2 times the largest `pg_wal_size_bytes` seen in normal operation (at least `max_wal_size`), and always well below the free space of the WAL volume.

## PostgresBackupStale

The newest successful backup is more than 25 hours old, or the stamp was last written that long ago. The stamp (`postgres_backup_last_success_timestamp_seconds`) is written by `bootstrap/backup.sh` only after its last step succeeded (dump, then `pg_restore --list` of the result), so a stale value means the last run failed or did not run, never that a half-written dump counted. First: run the backup by hand and read its output (`bootstrap/backup.sh`); the usual causes are the `app_backup` password secret missing or rotated, the backup volume full or read-only, `pg_dump` refusing to wait (`--lock-wait-timeout`: a migration holds `ACCESS EXCLUSIVE` on a table, find it with `select pid, usename, state, now() - xact_start from pg_stat_activity where state <> 'idle' order by 3 desc`), or the scheduler not firing (this module ships none: the operator's cron or CI job). Second: if the files are fresh but the stamp is old, the textfile collector is reading a different directory than the one the script writes, or the stamp file is not world-readable (it must be `0644` in a `0755` directory). Third: a backup that was never restored is not a backup; run the restore drill on a schedule and copy the volume off the host.

A long dump WILL trip `PostgresLongRunningTransaction` (open more than 300s): `pg_dump` holds one repeatable-read transaction for its whole run. That alert cannot exclude the backup user: the exporter's `pg_long_running_transactions_oldest_timestamp_seconds` is one number per instance (the oldest transaction of any user), with no `usename` label, so no expression can tell the dump from a stuck client. Do not silence the alert to make this one quiet. While a dump is running, a firing long-running-transaction alert whose oldest transaction belongs to `app_backup` (`select usename, now() - xact_start from pg_stat_activity where backend_type = 'client backend' order by 2 desc limit 1`) is expected and ends with the dump; one that outlasts the dump is real. The cost to know: that transaction also holds back vacuum for the dump's duration.

## PostgresBackupMetricAbsent

No `postgres_backup_last_success_timestamp_seconds` series exists at all for an hour: no backup has ever succeeded, or the textfile collector (the operator's node_exporter or equivalent, not part of this module) does not read the backup directory, or the stamp file was deleted. First: does the file exist in the backup directory and is it readable by the collector's user (`ls -l`, `0644`)? Second: does the collector's `--collector.textfile.directory` point at that directory, and does `curl` of the collector show the name? Third: if no stamp file exists, no backup ever finished: follow `PostgresBackupStale`. This alert and that one never fire together for the same cause: a present-but-old stamp is Stale, no stamp is Absent. Like `PostgresExporterAbsent` it has no job matcher, so in a Prometheus that scrapes several databases another database's stamp hides this one; scope it with `absent(postgres_backup_last_success_timestamp_seconds{job="<your job>"})`.
