-- The ONE msdb grant: the monitor login reads backup history (dbo.backupset) to report the age of the last full backup. A user for the login, SELECT on that
-- one table, no role membership. The user is dropped and recreated each run because 10-server.sql recreates the login (a new SID would orphan the old user).
IF DATABASE_PRINCIPAL_ID(N'monitor') IS NOT NULL DROP USER monitor;
CREATE USER monitor FOR LOGIN monitor;
GRANT SELECT ON OBJECT::dbo.backupset TO monitor;
