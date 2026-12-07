-- First start only (run as sa): the named administrator. sa is disabled right after, by 10-server.sql.
DECLARE @pw_ops nvarchar(128) = CAST(0x$(OPS_ADMIN_HEX) AS nvarchar(128));
DECLARE @sql_ops nvarchar(400) = N'CREATE LOGIN ops_admin WITH PASSWORD = ' + QUOTENAME(@pw_ops, N'''') + N', CHECK_POLICY = ON, DEFAULT_DATABASE = master';
EXEC (@sql_ops);
ALTER SERVER ROLE sysadmin ADD MEMBER ops_admin;
