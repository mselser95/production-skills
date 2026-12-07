-- Resource Governor (run as ops_admin in master). The ONLY server-side query limit SQL Server has for a user's own queries: a workload group for the
-- application logins, bounded by CPU time per request, memory-grant wait and parallelism. It is a CPU limit, not a wall-clock one. Idempotent: the
-- classifier is detached, dropped and recreated each run. Exempt on purpose (they land in the unlimited `default` group): app_migrator (DDL and index
-- builds legitimately run long inside migrate.sh), app_backup (BACKUP DATABASE), monitor (exporter), ops_admin. A request that exceeds
-- REQUEST_MAX_CPU_TIME_SEC is aborted (error 10961) only while trace flag 2422 is on: conf/mssql.conf sets it at startup.
ALTER RESOURCE GOVERNOR WITH (CLASSIFIER_FUNCTION = NULL);
ALTER RESOURCE GOVERNOR RECONFIGURE;
IF OBJECT_ID(N'dbo.fn_rg_classifier', N'FN') IS NOT NULL DROP FUNCTION dbo.fn_rg_classifier;
IF NOT EXISTS (SELECT 1 FROM sys.resource_governor_workload_groups WHERE name = N'g_app') CREATE WORKLOAD GROUP g_app USING [default];
ALTER WORKLOAD GROUP g_app WITH (REQUEST_MAX_CPU_TIME_SEC = 30, REQUEST_MEMORY_GRANT_TIMEOUT_SEC = 10, MAX_DOP = 4);
EXEC (N'CREATE FUNCTION dbo.fn_rg_classifier() RETURNS sysname WITH SCHEMABINDING AS BEGIN DECLARE @g sysname = N''default''; IF SUSER_SNAME() IN (N''app_rw'', N''app_ro'') SET @g = N''g_app''; RETURN @g; END');
ALTER RESOURCE GOVERNOR WITH (CLASSIFIER_FUNCTION = dbo.fn_rg_classifier);
ALTER RESOURCE GOVERNOR RECONFIGURE;
