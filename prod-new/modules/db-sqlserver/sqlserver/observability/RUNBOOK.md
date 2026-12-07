# SQL Server runbook

Alert names are headings below (lower-case, no spaces). Query as `monitor` (server state) or `ops_admin`:
`bash bootstrap/dc.sh exec -T sqlserver bash /bootstrap/sql.sh ops_admin -Q '...'`. The queries behind every metric are in `mssql.collector.yml` and `health-queries.sql`.

## Reading order

Availability first (`mssqldown`, `mssqlcollectorstale`), then security (`mssqlunencryptedconnections`, `mssqlfailedlogins`), then capacity, then performance.

## mssqldown

Scrape failed. `bash bootstrap/dc.sh --obs ps`, then `logs sqlserver` and `logs exporter`. The first start takes a minute; a restart loop with an out-of-memory message means `memorylimitmb` is above the container's limit (the check enforces the bound).

## mssqlcollectorstale

The exporter answers but its last good sample is old: a login or a query hangs. Look at `sys.dm_exec_requests` for the monitor session and at the exporter log; an expired or rotated `monitor` password is the usual cause (rewrite `mssql_exporter_config`).

## mssqlunencryptedconnections

`SELECT session_id, client_net_address, auth_scheme FROM sys.dm_exec_connections WHERE encrypt_option <> 'TRUE'`. Check `conf/mssql.conf` (`forceencryption = 1`, `tlsprotocols = 1.2`) was not edited and that the server was restarted with the file mounted read-only.

## mssqlblocking

`SELECT r.session_id, r.blocking_session_id, r.wait_type, r.wait_time, t.text FROM sys.dm_exec_requests r CROSS APPLY sys.dm_exec_sql_text(r.sql_handle) t WHERE r.blocking_session_id <> 0`. READ_COMMITTED_SNAPSHOT removes reader/writer blocking, so the blocker is a writer holding locks: find the head blocker and the open transaction (`sys.dm_tran_session_transactions`). Do not add NOLOCK.

## mssqldeadlocks

Read the `system_health` extended event session for the deadlock graph. Fix the access order or add the missing index; retry only the victim (error 1205) and only idempotent work.

## mssqllogspacehigh

`SELECT name, log_reuse_wait_desc FROM sys.databases`. Under SIMPLE recovery the log is reused at checkpoints: a long open transaction (`DBCC OPENTRAN`) is the cause. Do not shrink; fix the transaction. Under FULL recovery a missing log backup is the cause.

## mssqldatafilenearmax

The file approaches its MAXSIZE (fixed in `20-database.sql`). Archive or delete data first; raise MAXSIZE and the alert threshold together in a reviewed change. Never turn on auto-shrink.

## mssqlbackupstale

The alert fires on three different silences: the last full backup of `app` is older than 26 hours; the database was never backed up (the metric reports 100000 hours); or the series is missing altogether (`absent()`: the collector cannot read `msdb.dbo.backupset`, which is the monitor login's only msdb grant, `bootstrap/15-msdb.sql`). A backup job that is simply no longer scheduled lands in the first case, which is the point of alerting on age and not on the job's exit status. Run `bash bootstrap/dc.sh --profile backup run --rm backup`, then restore it elsewhere (the live lane's drill is the model). The backup file sits on the data volume: copy it off the host.

## mssqlquerystoreoff

`SELECT actual_state_desc, desired_state_desc, readonly_reason FROM sys.database_query_store_options` (in database app). A READ_ONLY state after hitting `MAX_STORAGE_SIZE_MB` is the usual cause: raise the cap or the cleanup threshold in `20-database.sql`, rerun the bootstrap.

## mssqlfailedlogins

`EXEC sys.sp_readerrorlog 0, 1, N'Login failed'` as ops_admin shows user and client address. A burst from one address is a guessing attempt: block it at the network. A steady stream from the application is a rotated or wrong password in its secret file.

## Queries cut off or timing out
Not an alert. First checks when a client reports a query that ended early or an error 10961 / timeout 258 / lock timeout 1222:
1. Who cut it? Error 10961 is Resource Governor (CPU past 30 s, `g_app`); 1222 is the session's `LOCK_TIMEOUT`; a driver "timeout expired" is the CLIENT command timeout, not the server.
2. As ops_admin: `SELECT s.session_id, s.login_name, g.name FROM sys.dm_exec_sessions s JOIN sys.dm_resource_governor_workload_groups g ON g.group_id = s.group_id` (a login that should be in `g_app` and sits in `default` has no limit); `SELECT * FROM sys.resource_governor_configuration`; `DBCC TRACESTATUS(2422, -1)` (off means the CPU limit raises an event only).
3. Find the query: Query Store top by CPU/duration, and `sys.dm_exec_requests` with `blocking_session_id`. Fix the query or index before raising `REQUEST_MAX_CPU_TIME_SEC`.
4. A legitimate long job (migration, backup, report) runs as a login in `default` or gets its own group; never raise the limit for `app_rw`/`app_ro` for one job.
