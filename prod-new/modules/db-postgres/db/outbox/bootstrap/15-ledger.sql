-- 15-ledger.sql - the migration ledger (outbox overlay init file; runs after 10-roles.sh, as the bootstrap superuser).
-- The runner (py/migrate.py) records every applied migration here, in the SAME transaction as the
-- migration. The ledger is outside what a migration can touch: its own schema, owned by a role nobody
-- logs in as; the migrator may READ the table and may only INSERT through record_migration(), which
-- accepts exactly the next version of a stream. A migration (running as the migrator) therefore cannot
-- UPDATE, DELETE, TRUNCATE or DROP the ledger, and cannot skip a version. Idempotent. (The base roles.sql is closed by the backup text check: no
-- dollar-quoted block, no new statement naming app_backup; the ledger lives here, with the runner's first user.)
SELECT 'CREATE ROLE app_ledger NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS'
 WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_ledger')
\gexec
ALTER ROLE app_ledger NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
CREATE SCHEMA IF NOT EXISTS app_meta AUTHORIZATION app_ledger;
ALTER SCHEMA app_meta OWNER TO app_ledger;
REVOKE ALL ON SCHEMA app_meta FROM PUBLIC;
GRANT USAGE ON SCHEMA app_meta TO app_migrator, app_backup;
CREATE TABLE IF NOT EXISTS app_meta.schema_migrations (
  stream     text        NOT NULL CHECK (stream ~ '^[a-z][a-z0-9_]{0,31}$'),
  version    integer     NOT NULL CHECK (version > 0),
  name       text        NOT NULL,
  checksum   text        NOT NULL CHECK (checksum ~ '^[0-9a-f]{64}$'),
  applied_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  applied_by name        NOT NULL DEFAULT session_user,
  PRIMARY KEY (stream, version)
);
ALTER TABLE app_meta.schema_migrations OWNER TO app_ledger;
REVOKE ALL ON app_meta.schema_migrations FROM PUBLIC;
GRANT SELECT ON app_meta.schema_migrations TO app_migrator, app_backup;
CREATE OR REPLACE FUNCTION app_meta.record_migration(p_stream text, p_version integer, p_name text, p_checksum text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $fn$
DECLARE cur integer;
BEGIN
  SELECT coalesce(max(m.version), 0) INTO cur FROM app_meta.schema_migrations AS m WHERE m.stream = p_stream;
  IF p_version <> cur + 1 THEN
    RAISE EXCEPTION 'ledger: stream % is at version %, so the next version is %, not %', p_stream, cur, cur + 1, p_version
      USING ERRCODE = 'check_violation';
  END IF;
  INSERT INTO app_meta.schema_migrations (stream, version, name, checksum) VALUES (p_stream, p_version, p_name, p_checksum);
END
$fn$;
ALTER FUNCTION app_meta.record_migration(text, integer, text, text) OWNER TO app_ledger;
REVOKE ALL ON FUNCTION app_meta.record_migration(text, integer, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION app_meta.record_migration(text, integer, text, text) TO app_migrator;
