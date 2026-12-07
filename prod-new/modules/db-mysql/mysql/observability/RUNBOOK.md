# MariaDB runbook

Every alert in `alerts/mysql.rules.yml` links to the heading of the same name below. Operators connect as root over the socket with
`bash bootstrap/dc.sh exec mysql bash /bootstrap/sql.sh -e '<sql>'` (it reads the secret file into a temporary option file: no password on argv or in the environment). The server runs MariaDB; the commands are the `mariadb` names.

## MysqlDown
The exporter cannot log in (`mysql_up == 0`) or the server is down.
1. `bash bootstrap/dc.sh ps` and `bash bootstrap/dc.sh logs --tail 100 mysql`
2. `bash bootstrap/dc.sh exec mysql bash /bootstrap/sql.sh -e 'SELECT 1'`
3. `bash bootstrap/dc.sh exec mysql df -h /var/lib/mysql`
Fix: a full disk, an OOM kill (raise `mem_limit`, then lower `innodb_buffer_pool_size`), a certificate that expired
(re-run `bootstrap/tls-init.sh` in dev, reissue in prod) or a rotated monitor password not copied into `exporter_cnf`.
Never delete the `mysql-data` volume to cure a start failure.

## MysqlExporterAbsent
No `mysql_up` series at all: the exporter is dead or unscraped, so `MysqlDown` cannot fire.
1. `bash bootstrap/dc.sh --obs ps exporter`
2. `bash bootstrap/dc.sh --obs logs --tail 50 exporter`
3. check the Prometheus target page for the job and its address (`:9104`).
Fix: start the exporter, repair its `exporter_cnf` (user monitor, `ssl-ca`) or the scrape config.

## MysqlRestarted
Uptime below 300 seconds.
1. `bash bootstrap/dc.sh logs --since 15m mysql | grep -iE 'shutdown|signal|oom|error'`
2. `docker inspect -f '{{.State.OOMKilled}} {{.State.ExitCode}}' $(bash bootstrap/dc.sh ps -q mysql)`
3. `bash bootstrap/dc.sh exec mysql bash /bootstrap/sql.sh -e "SHOW GLOBAL STATUS LIKE 'Uptime'"`
Fix: an OOM kill means the buffer pool plus per-connection memory exceeds the limit. Crash recovery is automatic; if it loops, restore (README).

## MysqlConnectionsHigh
Threads connected are above 80 percent of `max_connections`.
1. `SHOW FULL PROCESSLIST;` (through `sql.sh`)
2. `SELECT user, COUNT(*) FROM information_schema.processlist GROUP BY user ORDER BY 2 DESC;`
3. `SHOW GLOBAL STATUS LIKE 'Max_used_connections';`
Fix: a service without a pool cap or a leaked connection. Size pools by CLIENT.md; raising `max_connections` is the last resort.

## MysqlSlowQueries
Slow queries per second above 1 (threshold `long_query_time = 0.5`).
1. `bash bootstrap/dc.sh exec mysql tail -n 50 /var/log/mysql/slow.log`
2. `SELECT digest_text, count_star, ROUND(sum_timer_wait/1e12,2) AS total_s FROM performance_schema.events_statements_summary_by_digest ORDER BY sum_timer_wait DESC LIMIT 10;`
3. `EXPLAIN FORMAT=JSON <the statement>` and compare with `gates/expect/`.
Fix: add or reorder an index through a NEW numbered migration, then add its query and expectation to the plan gate.

## MysqlAbortedConnects
Connection attempts are failing before login finishes.
1. `bash bootstrap/dc.sh logs --tail 100 mysql | grep -i 'access denied\|aborted'`
2. `SHOW GLOBAL STATUS LIKE 'Aborted_connects';` and `SHOW GLOBAL STATUS LIKE 'Ssl_accepts';`
3. `SELECT user, host FROM mysql.user;` (through `sql.sh`)
Fix: a client without TLS (the server refuses it by design: configure the client), a stale password after rotation, or a scan from an
unexpected network (restrict the port).

## MysqlRowLockWaits
Row lock waits per second above 5.
1. `SELECT * FROM information_schema.innodb_trx ORDER BY trx_started LIMIT 10;`
2. `SELECT * FROM information_schema.innodb_lock_waits;`
3. `SHOW ENGINE INNODB STATUS\G` (section LATEST DETECTED DEADLOCK)
Fix: shorten the transaction, touch rows in one fixed order, move queue claims to `FOR UPDATE SKIP LOCKED` (CLIENT.md), kill the
blocker only after you know what it is: `KILL <trx_mysql_thread_id>;`.

## MysqlBinlogSizeHigh
The binary logs (`mysql_binlog_size_bytes`) are above 4 GB: the data disk is filling with logs, not rows.
1. `bash bootstrap/dc.sh exec mysql bash /bootstrap/sql.sh -e 'SHOW BINARY LOGS'`
2. `bash bootstrap/dc.sh exec mysql bash /bootstrap/sql.sh -e 'SELECT @@binlog_expire_logs_seconds, @@max_binlog_size'`
3. `bash bootstrap/dc.sh exec mysql df -h /var/lib/mysql`
Fix: find the write burst (a bulk job, a runaway loop). Expiry is 7 days; lower `binlog_expire_logs_seconds` only after a newer full
backup exists, then `PURGE BINARY LOGS BEFORE NOW() - INTERVAL 1 DAY;` as root. A replica or point-in-time recovery needs the logs not yet shipped.
Gap: the slow log is not exposed by the exporter; it is capped by design (a 128 MB tmpfs, see `conf/10-hardening.cnf`).

## MysqlBackupStale
`mysql_backup_last_success_timestamp_seconds` is older than 25 hours: the last hot backup is too old to restore from.
1. `bash bootstrap/dc.sh run --rm backup` (profile backup; BACKUP_DIR must not exist yet, so move or archive `backups/full` first) and read its output.
2. `cat backups/backup_last_success.prom` shows the stamp the script wrote after the last good `--prepare`.
3. Run the restore drill (`scripts/mysql-live.sh`, README "Restore drill"): an untested backup is not a backup.
Fix: a failed run leaves the old stamp, so read why it failed (backup account password, a full disk, `backups/full` already present). Copy `backups/` off the host.

## MysqlBackupMetricAbsent
No backup freshness series for 1h: no backup ever ran, or the operator's textfile collector does not read the directory holding `backup_last_success.prom`.
The exporter (mysqld_exporter) cannot read files; point node_exporter's `--collector.textfile.directory` at the backups directory.
Run the backup once, check the file exists, then check the scrape.
