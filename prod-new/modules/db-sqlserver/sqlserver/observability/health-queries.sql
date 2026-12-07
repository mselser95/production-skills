-- Health and metrics queries for the `monitor` login (VIEW SERVER STATE only). One result set each; scrape them with any SQL exporter.
-- up: the engine answers.
SELECT 1 AS up;
-- connections by encryption (every row must be TRUE: encryption is forced).
SELECT encrypt_option, COUNT(*) AS sessions FROM sys.dm_exec_connections GROUP BY encrypt_option;
-- memory and file pressure.
SELECT counter_name, cntr_value FROM sys.dm_os_performance_counters WHERE counter_name IN (N'Total Server Memory (KB)', N'Target Server Memory (KB)', N'Page life expectancy', N'Batch Requests/sec', N'Transactions/sec', N'Log Growths', N'Data File(s) Size (KB)', N'Log File(s) Used Size (KB)');
-- blocking right now (waiting more than 5 seconds).
SELECT blocking_session_id, wait_type, wait_time FROM sys.dm_exec_requests WHERE blocking_session_id <> 0 AND wait_time > 5000;
-- backup freshness: hours since the last full backup of each user database (alert when NULL or above 26).
SELECT d.name, DATEDIFF(HOUR, MAX(b.backup_finish_date), SYSUTCDATETIME()) AS hours_since_full FROM sys.databases AS d LEFT JOIN msdb.dbo.backupset AS b ON b.database_name = d.name AND b.type = 'D' WHERE d.database_id > 4 GROUP BY d.name;
-- Query Store must be on for database app.
SELECT name, is_query_store_on, is_read_committed_snapshot_on FROM sys.databases WHERE name = N'app';
