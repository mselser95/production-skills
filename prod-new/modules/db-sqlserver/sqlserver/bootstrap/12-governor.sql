-- Resource Governor (run as ops_admin in master). The ONLY server-side query limit SQL Server has for a user's own queries: a workload group for the
-- application logins, bounded by CPU time per request, memory-grant wait and parallelism. It is a CPU limit, not a wall-clock one. Idempotent: the
-- classifier is detached, dropped and recreated each run. Exempt on purpose (they land in the unlimited `default` group): app_migrator (DDL and index
-- builds legitimately run long inside migrate.sh), app_backup (BACKUP DATABASE), monitor (exporter), ops_admin. A request that exceeds
-- REQUEST_MAX_CPU_TIME_SEC is aborted (error 10961) only while trace flag 2422 is on: conf/mssql.conf sets it at startup.
-- EDITION GUARD: Resource Governor is an Enterprise-edition feature in SQL Server 2022 (Developer and Evaluation report EngineEdition 3 too); on Standard,
-- Web and Express every statement below is skipped, so init.sh does not fail and no limit exists. One variable guards each single statement (no BEGIN..END
-- block, so no statement shape changes); CREATE FUNCTION stays inside EXEC, because it must be the first statement of its own batch.
DECLARE @rg int = CASE WHEN CAST(SERVERPROPERTY(N'EngineEdition') AS int) = 3 THEN 1 ELSE 0 END;
IF @rg = 1 ALTER RESOURCE GOVERNOR WITH (CLASSIFIER_FUNCTION = NULL);
IF @rg = 1 ALTER RESOURCE GOVERNOR RECONFIGURE;
IF @rg = 1 AND OBJECT_ID(N'dbo.fn_rg_classifier', N'FN') IS NOT NULL DROP FUNCTION dbo.fn_rg_classifier;
IF @rg = 1 AND NOT EXISTS (SELECT 1 FROM sys.resource_governor_workload_groups WHERE name = N'g_app') CREATE WORKLOAD GROUP g_app USING [default];
IF @rg = 1 ALTER WORKLOAD GROUP g_app WITH (REQUEST_MAX_CPU_TIME_SEC = 30, REQUEST_MEMORY_GRANT_TIMEOUT_SEC = 10, MAX_DOP = 4);
IF @rg = 1 EXEC (N'CREATE FUNCTION dbo.fn_rg_classifier() RETURNS sysname WITH SCHEMABINDING AS BEGIN DECLARE @g sysname = N''default''; IF SUSER_SNAME() IN (N''app_rw'', N''app_ro'') SET @g = N''g_app''; RETURN @g; END');
IF @rg = 1 ALTER RESOURCE GOVERNOR WITH (CLASSIFIER_FUNCTION = dbo.fn_rg_classifier);
IF @rg = 1 ALTER RESOURCE GOVERNOR RECONFIGURE;
IF @rg = 0 PRINT N'resource governor is unavailable in this edition: no server-side CPU limit';
