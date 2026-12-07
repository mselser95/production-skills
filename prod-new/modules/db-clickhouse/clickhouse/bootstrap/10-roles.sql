-- 10-roles.sql - the ONLY place accounts, roles, profiles, quotas and grants are made (the check parses this file; no privilege SQL
-- appears in any shell file). init.sh prepends `SET param_pw_<account> = '<sha256 hex>'` lines on stdin: the server only ever
-- sees a hash, never a password, and no SQL is built by substituting a secret into a template.
-- Every statement is CREATE ... OR REPLACE, so a second run converges to this file and drops stale grants.
-- Role model:  migrator (DDL in app, no DROP/TRUNCATE) | ledger (writes the ledger and the lock, nothing else) | app_rw | app_ro
--              | monitor (system tables only) | backup (BACKUP privilege only).

CREATE ROLE OR REPLACE r_migrator;
CREATE ROLE OR REPLACE r_ledger;
CREATE ROLE OR REPLACE r_app_rw;
CREATE ROLE OR REPLACE r_app_ro;
CREATE ROLE OR REPLACE r_monitor;
CREATE ROLE OR REPLACE r_backup;

GRANT CREATE TABLE, CREATE VIEW, ALTER ADD COLUMN, ALTER ADD INDEX, ALTER MATERIALIZE INDEX, ALTER ADD PROJECTION, ALTER MATERIALIZE PROJECTION, ALTER COMMENT COLUMN, SELECT, INSERT ON app.* TO r_migrator;
GRANT SELECT, INSERT ON app_meta.schema_migrations TO r_ledger;
GRANT CREATE TABLE, DROP TABLE, SHOW TABLES ON app_meta.migration_lock TO r_ledger;
GRANT SELECT ON system.tables TO r_ledger;
GRANT SELECT, INSERT ON app.* TO r_app_rw;
GRANT SELECT ON app.* TO r_app_ro;
GRANT SELECT ON system.metrics TO r_monitor;
GRANT SELECT ON system.events TO r_monitor;
GRANT SELECT ON system.asynchronous_metrics TO r_monitor;
GRANT SELECT ON system.parts TO r_monitor;
GRANT SELECT ON system.merges TO r_monitor;
GRANT SELECT ON system.mutations TO r_monitor;
GRANT SELECT ON system.disks TO r_monitor;
GRANT SELECT ON system.errors TO r_monitor;
GRANT SELECT ON system.backups TO r_monitor;
GRANT SELECT ON system.replicas TO r_monitor;
GRANT BACKUP ON app.* TO r_backup;
GRANT WRITE ON DISK TO r_backup;

CREATE USER OR REPLACE app_migrator IDENTIFIED WITH sha256_hash BY {pw_migrator:String} HOST ANY;
CREATE USER OR REPLACE app_ledger   IDENTIFIED WITH sha256_hash BY {pw_ledger:String}   HOST ANY;
CREATE USER OR REPLACE app_rw       IDENTIFIED WITH sha256_hash BY {pw_app_rw:String}   HOST ANY;
CREATE USER OR REPLACE app_ro       IDENTIFIED WITH sha256_hash BY {pw_app_ro:String}   HOST ANY;
CREATE USER OR REPLACE monitor      IDENTIFIED WITH sha256_hash BY {pw_monitor:String}  HOST ANY;
CREATE USER OR REPLACE backup       IDENTIFIED WITH sha256_hash BY {pw_backup:String}   HOST ANY;
GRANT r_migrator TO app_migrator;
GRANT r_ledger TO app_ledger;
GRANT r_app_rw TO app_rw;
GRANT r_app_ro TO app_ro;
GRANT r_monitor TO monitor;
GRANT r_backup TO backup;

-- Per-account limits. CONST makes a setting immutable for the session; MAX caps what the client may raise it to.
CREATE SETTINGS PROFILE OR REPLACE migrator_p SETTINGS readonly = 0 CONST, allow_ddl = 1 CONST, max_memory_usage = 1073741824 MAX 1073741824, max_execution_time = 300 MAX 300 TO app_migrator;
CREATE SETTINGS PROFILE OR REPLACE ledger_p   SETTINGS readonly = 0 CONST, allow_ddl = 1 CONST, max_memory_usage = 134217728 MAX 134217728, max_execution_time = 30 MAX 30 TO app_ledger;
CREATE SETTINGS PROFILE OR REPLACE app_rw_p   SETTINGS readonly = 0 CONST, max_memory_usage = 1073741824 MAX 1073741824, max_execution_time = 30 MAX 30, async_insert = 1, wait_for_async_insert = 1 CONST TO app_rw;
CREATE SETTINGS PROFILE OR REPLACE app_ro_p   SETTINGS readonly = 1 CONST, max_memory_usage = 536870912 MAX 536870912, max_execution_time = 10 MAX 10, max_rows_to_read = 100000000 MAX 100000000 TO app_ro;
CREATE SETTINGS PROFILE OR REPLACE monitor_p  SETTINGS readonly = 1 CONST, max_memory_usage = 134217728 MAX 134217728, max_execution_time = 5 MAX 5 TO monitor;
CREATE SETTINGS PROFILE OR REPLACE backup_p   SETTINGS readonly = 0 CONST, max_memory_usage = 1073741824 MAX 1073741824, max_execution_time = 3600 MAX 3600 TO backup;

CREATE QUOTA OR REPLACE q_app_rw FOR INTERVAL 1 hour MAX queries = 1000000, errors = 10000, execution_time = 7200 TO app_rw;
CREATE QUOTA OR REPLACE q_app_ro FOR INTERVAL 1 hour MAX queries = 100000, errors = 1000, read_rows = 10000000000, execution_time = 3600 TO app_ro;
