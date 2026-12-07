-- Server level (run as ops_admin). Contained users need the instance option; monitor is the one login (server-state DMVs need a login).
EXEC sp_configure N'contained database authentication', 1;
RECONFIGURE;
IF SUSER_ID(N'monitor') IS NOT NULL DROP LOGIN monitor;
DECLARE @pw_monitor nvarchar(128) = CAST(0x$(MONITOR_HEX) AS nvarchar(128));
DECLARE @sql_monitor nvarchar(400) = N'CREATE LOGIN monitor WITH PASSWORD = ' + QUOTENAME(@pw_monitor, N'''') + N', CHECK_POLICY = ON, DEFAULT_DATABASE = master';
EXEC (@sql_monitor);
GRANT VIEW SERVER STATE TO monitor;
ALTER LOGIN sa DISABLE;
