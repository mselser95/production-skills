# Oracle runbook

Every alert in `alerts/oracle.rules.yml` links to the heading of the same name below. Operators connect as SYS by OS authentication inside the
container with `bash bootstrap/dc.sh exec oracle bash /bootstrap/sql.sh -e '<sql>'` (no password anywhere). EVERY first-look query below reads a
plain dictionary or `V$` view: none uses AWR, ASH, ADDM, SQL Tuning Advisor or any other licensed pack view (the check refuses those names).

## OracleDown
The exporter cannot log in (`oracledb_up == 0`) or the database is down.
1. `bash bootstrap/dc.sh ps` and `bash bootstrap/dc.sh logs --tail 100 oracle`
2. `bash bootstrap/dc.sh exec oracle bash /bootstrap/healthcheck.sh; echo $?`
3. `bash bootstrap/dc.sh exec oracle bash /bootstrap/sql.sh -e "SELECT status FROM v\$instance;"`
Fix: a full disk, an OOM kill (raise `mem_limit`; the Free edition uses at most 2 GB for the database), a locked or expired `ORA_MONITOR`
(`SELECT username, account_status FROM dba_users WHERE username = 'ORA_MONITOR';` then re-run `init.sh`, which re-applies the password), or a rotated password not copied into `exporter_config.yaml`.

## OracleExporterAbsent
No `oracledb_up` series at all: the exporter is dead or unscraped, so `OracleDown` cannot fire.
1. `bash bootstrap/dc.sh --obs ps exporter`
2. `bash bootstrap/dc.sh --obs logs --tail 50 exporter`
3. check the Prometheus target page for the job and its address (`exporter:9161`).
Fix: start the exporter, regenerate its config with `bootstrap/exporter-config.sh`, or repair the scrape config.

## OracleRestarted
Instance uptime below 300 seconds.
1. `bash bootstrap/dc.sh logs --since 15m oracle | grep -iE 'ORA-|shutdown|killed'`
2. `docker inspect -f '{{.State.OOMKilled}} {{.State.ExitCode}}' $(bash bootstrap/dc.sh ps -q oracle)`
3. `bash bootstrap/dc.sh exec oracle bash /bootstrap/sql.sh -e "SELECT startup_time FROM v\$instance;"`
Fix: an OOM kill means the SGA plus PGA plus the listener exceed the limit. Instance recovery is automatic on start; if it loops, restore (README, Backup).

## OracleSessionsHigh
Sessions in use are above 80 percent of the `sessions` limit (derived from `processes`: 200 processes -> 322 sessions on this image).
1. `SELECT status, type, COUNT(*) FROM v$session GROUP BY status, type;`
2. `SELECT username, machine, program, COUNT(*) FROM v$session WHERE type = 'USER' GROUP BY username, machine, program ORDER BY 4 DESC;`
3. `SELECT resource_name, current_utilization, max_utilization, limit_value FROM v$resource_limit WHERE resource_name IN ('sessions','processes');`
Fix: a pool without a maximum, a leak, or a limit that is too low for the pool sizes: pool maximum x instances must stay below `sessions` minus the module's own accounts (README, Connection rule).

## OracleProcessesHigh
Processes above 80 percent of the `processes` limit: the next connection fails with ORA-00020. Same queries as OracleSessionsHigh. Raising `processes` needs a restart (`ALTER SYSTEM SET processes=... SCOPE=SPFILE`) and the Free edition's memory cap still applies.

## OracleBlockedSessions
A session has waited over a minute for a lock held by another.
1. `SELECT sid, serial#, blocking_session, ROUND(wait_time_micro/1000000) AS waited_s, event, sql_id FROM v$session WHERE blocking_session IS NOT NULL;`
2. `SELECT s.sid, s.serial#, s.username, s.status, s.program, t.start_date FROM v$session s JOIN v$transaction t ON t.addr = s.taddr;`
3. `SELECT sql_text FROM v$sql WHERE sql_id = '<sql_id of the blocker>';`
Fix: commit or roll back the blocker's application; as the last resort `ALTER SYSTEM KILL SESSION 'sid,serial#' IMMEDIATE;` (the blocker's transaction rolls back).

## OracleTablespaceHigh
A tablespace is between 85 and 95 percent of its maximum size.
1. `SELECT tablespace_name, ROUND(used_percent,1) FROM dba_tablespace_usage_metrics;`
2. `SELECT segment_name, ROUND(SUM(bytes)/1048576) mb FROM dba_segments WHERE owner = 'APP_MIGRATOR' GROUP BY segment_name ORDER BY 2 DESC FETCH FIRST 10 ROWS ONLY;`
Fix: archive or delete data, or raise the datafile's MAXSIZE (`ALTER DATABASE DATAFILE ... AUTOEXTEND ON MAXSIZE ...`). The Free edition's cap is 12 GB of user data in total.

## OracleTablespaceFull
Above 95 percent. Same queries; act now: the next extent may fail with ORA-01653 and the application sees errors.

## OracleFailedLogons
More than 10 failed logons in 5 minutes.
1. `SELECT event_timestamp, dbusername, os_username, userhost, return_code FROM unified_audit_trail WHERE action_name = 'LOGON' AND return_code <> 0 ORDER BY event_timestamp DESC FETCH FIRST 20 ROWS ONLY;`
2. `SELECT username, account_status, lock_date FROM dba_users WHERE account_status <> 'OPEN' AND oracle_maintained = 'N';`
Fix: ORA-01017 from one host is a wrong password in a deployment; from many hosts it is a guess (the profile locks an account after 5 failures for 15 minutes: ORA-28000). The unified audit queue is flushed on a timer: `EXEC DBMS_AUDIT_MGMT.FLUSH_UNIFIED_AUDIT_TRAIL;` makes the newest rows visible at once.

## OracleLongTransaction
A transaction has been open for over 15 minutes.
1. `SELECT s.sid, s.serial#, s.username, s.status, s.program, t.start_date, t.used_ublk FROM v$transaction t JOIN v$session s ON s.taddr = t.addr ORDER BY t.start_date;`
2. `SELECT sid, event, ROUND(wait_time_micro/1000000) AS waited_s FROM v$session WHERE status = 'ACTIVE' AND type = 'USER';`
Fix: an application that holds a transaction open across a user pause or a retry loop; it holds row locks and undo. Fix the application; kill the session only as a last resort.

## OracleUndoPressure
ORA-01555 (snapshot too old) or ORA-30036 (undo out of space) in the last 4 hours.
1. `SELECT begin_time, undoblks, maxquerylen, ssolderrcnt, nospaceerrcnt FROM v$undostat ORDER BY begin_time DESC FETCH FIRST 12 ROWS ONLY;`
2. `SHOW PARAMETER undo_retention` and `SELECT tablespace_name, ROUND(used_percent,1) FROM dba_tablespace_usage_metrics WHERE tablespace_name LIKE 'UNDO%';`
Fix: a query that runs longer than `undo_retention` (900 s) while the data changes: shorten the query or raise `undo_retention` and the undo tablespace; for 30036 find the big transaction (OracleLongTransaction).

## OracleScrapeErrors
The exporter's last scrape had an error: one of the metric queries failed.
1. `bash bootstrap/dc.sh --obs logs --tail 50 exporter | grep -i error`
2. `SELECT table_name, privilege FROM dba_tab_privs WHERE grantee = 'ORA_MONITOR' ORDER BY 1;` (compare with bootstrap/10-roles.sql)
Fix: re-run `bash bootstrap/dc.sh exec oracle bash /bootstrap/init.sh`, which re-applies every grant.

## OracleUserDataNearFreeCap
Permanent user tablespaces hold over 80 percent of the Free edition's 12 GB cap on user data.
1. `SELECT tablespace_name, ROUND(used_space * 8192 / 1048576) AS used_mb FROM dba_tablespace_usage_metrics ORDER BY 2 DESC;`
2. `SELECT owner, segment_name, ROUND(SUM(bytes)/1048576) AS mb FROM dba_segments WHERE owner NOT IN ('SYS','SYSTEM') GROUP BY owner, segment_name ORDER BY 3 DESC FETCH FIRST 10 ROWS ONLY;`
Fix: archive or delete data (and `PURGE RECYCLEBIN`: dropped tables still count until purged), or move to a licensed edition: the cap is part of the Free terms and the server enforces it.

## OracleTempHigh
The temporary tablespace is more than 80 percent used.
1. `SELECT tablespace_name, ROUND(used_percent,1) FROM dba_tablespace_usage_metrics WHERE tablespace_name LIKE 'TEMP%';`
2. `SELECT s.sid, s.username, s.sql_id, u.tablespace, u.blocks FROM v$tempseg_usage u JOIN v$session s ON s.saddr = u.session_addr ORDER BY u.blocks DESC FETCH FIRST 10 ROWS ONLY;`
Fix: a query sorting or hashing more than the PGA target holds (`pga_aggregate_target`): add the missing index or limit the result; raise the temp file's MAXSIZE only after that.

## OracleRedoSwitchRateHigh
More than 30 online redo log switches in the last hour.
1. `SELECT TO_CHAR(first_time,'YYYY-MM-DD HH24') AS hour, COUNT(*) AS switches FROM v$log_history WHERE first_time > SYSDATE - 1 GROUP BY TO_CHAR(first_time,'YYYY-MM-DD HH24') ORDER BY 1;`
2. `SELECT group#, bytes/1048576 AS mb, status FROM v$log;`
Fix: a bulk load or a mass update (batch it, commit in chunks), or redo groups that are too small for the write rate (add larger groups: `ALTER DATABASE ADD LOGFILE ...`, drop the small ones once INACTIVE).

## OracleAccountExpiry
A module account's password expires within 14 days (or has expired). The service profile `APP_PROFILE` has `PASSWORD_LIFE_TIME UNLIMITED`, so this fires only if someone changed the profile or an account.
1. `SELECT username, account_status, expiry_date, profile FROM dba_users WHERE username IN ('APP_MIGRATOR','APP_LEDGER','APP_RW','APP_RO','ORA_MONITOR');`
2. `SELECT limit FROM dba_profiles WHERE profile = 'APP_PROFILE' AND resource_name = 'PASSWORD_LIFE_TIME';`
Fix: put the account back on `APP_PROFILE` (`ALTER USER ... PROFILE app_profile`) and re-run `init.sh`, or rotate the password (README, Rotating a password).

## OracleAccountNotOpen
A module account is locked or expired. Existing pooled sessions keep working until the pool recycles them, then the application cannot connect: act before that.
1. `SELECT username, account_status, lock_date, expiry_date FROM dba_users WHERE username IN ('APP_MIGRATOR','APP_LEDGER','APP_RW','APP_RO','ORA_MONITOR');`
2. `SELECT event_timestamp, dbusername, userhost, return_code FROM unified_audit_trail WHERE action_name = 'LOGON' AND return_code <> 0 ORDER BY event_timestamp DESC FETCH FIRST 10 ROWS ONLY;`
Fix: `LOCKED(TIMED)` (ORA-28000) after 5 wrong passwords opens by itself after 15 minutes, or `ALTER USER x ACCOUNT UNLOCK`; find the client with the wrong password first (userhost above).

