-- ledger.sql - the migration ledger and the lock row. Run as SYS in the PDB. The tables belong to APP_META (a schema nobody can log in
-- as); the runner's account APP_LEDGER holds only DML on the ledger (no DDL), so a migration (run as APP_MIGRATOR)
-- cannot read, forge, edit or drop the ledger: the server refuses it (proved by oracle-live.sh).
whenever sqlerror exit failure rollback
set define off verify off feedback off
ALTER SESSION SET CURRENT_SCHEMA = app_meta;
CREATE TABLE IF NOT EXISTS schema_migrations (
  version     NUMBER(6)           NOT NULL,
  name        VARCHAR2(120 CHAR)  NOT NULL,
  checksum    CHAR(64)            NOT NULL,
  state       VARCHAR2(10)        NOT NULL,
  started_at  TIMESTAMP(6) WITH TIME ZONE DEFAULT SYSTIMESTAMP NOT NULL,
  applied_at  TIMESTAMP(6) WITH TIME ZONE,
  CONSTRAINT schema_migrations_pk PRIMARY KEY (version),
  CONSTRAINT schema_migrations_state_chk CHECK (state IN ('started','applied')),
  CONSTRAINT schema_migrations_sum_chk CHECK (REGEXP_LIKE(checksum, '^[0-9a-f]{64}$'))
);
-- one row, locked FOR UPDATE by the runner for the whole run (a row lock dies with its session: no stale lock after a kill)
CREATE TABLE IF NOT EXISTS migration_lock (id NUMBER(1) NOT NULL, CONSTRAINT migration_lock_pk PRIMARY KEY (id), CONSTRAINT migration_lock_one CHECK (id = 1));
MERGE INTO migration_lock l USING (SELECT 1 id FROM dual) s ON (l.id = s.id) WHEN NOT MATCHED THEN INSERT (id) VALUES (1);
COMMIT;
-- DELETE is there only so `migrate.sh repair` can remove a started row
GRANT SELECT, INSERT, UPDATE, DELETE ON app_meta.schema_migrations TO app_ledger;
GRANT SELECT, UPDATE ON app_meta.migration_lock TO app_ledger;
exit 0
