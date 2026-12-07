-- Schemas and the migration ledger (run as ops_admin inside database app). The ledger has its own schema: app roles have no grant on it,
-- and the migrator may only SELECT and INSERT (30-roles.sql), so migration SQL can neither edit nor drop the history.
IF SCHEMA_ID(N'app') IS NULL EXEC(N'CREATE SCHEMA app AUTHORIZATION dbo');
IF SCHEMA_ID(N'migrations') IS NULL EXEC(N'CREATE SCHEMA migrations AUTHORIZATION dbo');
IF OBJECT_ID(N'migrations.ledger', N'U') IS NULL CREATE TABLE migrations.ledger (version int NOT NULL, name nvarchar(200) NOT NULL, checksum char(64) NOT NULL, applied_at datetime2(3) NOT NULL CONSTRAINT df_ledger_applied DEFAULT SYSUTCDATETIME(), applied_by sysname NOT NULL CONSTRAINT df_ledger_by DEFAULT ORIGINAL_LOGIN(), CONSTRAINT pk_ledger PRIMARY KEY CLUSTERED (version));
