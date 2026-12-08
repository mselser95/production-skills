-- outbox-roles.sql - the relay's role, the `outbox` schema and the privileges on what migrations create in it.
-- Run by 16-outbox-roles.sh as the bootstrap superuser AFTER roles.sql (the roles it names exist). Idempotent.
--
-- Privileges are default privileges on the SCHEMA, so a table the migrator creates later carries exactly
-- these grants and no migration needs (or may hold) a GRANT:
--   app_rw          INSERT on tables. Nothing else: no SELECT (so no INSERT ... RETURNING), no UPDATE, no
--                   DELETE, no TRUNCATE. The application can add an event inside its own transaction and
--                   cannot read, change or remove one.
--   app_outbox_relay SELECT, UPDATE, DELETE on tables of this schema and nothing in the `app` schema: it
--                   reads rows, marks them, deletes the published ones; it cannot insert, and it has no
--                   access to a business table. What UPDATE may change is fenced by a trigger (migration 0002).
--   app_backup      SELECT (a dump).
--   app_ro          nothing: a payload can carry data the read-only role has no business reading.
-- Password: stdin via \password, as roles.sql does (no cleartext in SQL text).
\set ON_ERROR_STOP on
SET log_statement = 'none';
SET log_min_error_statement = 'panic';
SET log_min_duration_statement = -1;
SET pg_stat_statements.track = 'none';

SELECT current_database() AS db \gset

SELECT 'CREATE ROLE app_outbox_relay'
 WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_outbox_relay')
\gexec
ALTER ROLE app_outbox_relay LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS
  CONNECTION LIMIT 10;
\password app_outbox_relay

GRANT CONNECT ON DATABASE :"db" TO app_outbox_relay;

CREATE SCHEMA IF NOT EXISTS outbox AUTHORIZATION app_owner;
ALTER SCHEMA outbox OWNER TO app_owner;
REVOKE ALL ON SCHEMA outbox FROM PUBLIC;
GRANT USAGE, CREATE ON SCHEMA outbox TO app_migrator;
GRANT USAGE ON SCHEMA outbox TO app_rw, app_outbox_relay, app_backup;

ALTER DEFAULT PRIVILEGES FOR ROLE app_migrator IN SCHEMA outbox GRANT INSERT ON TABLES TO app_rw;
ALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA outbox GRANT INSERT ON TABLES TO app_rw;
ALTER DEFAULT PRIVILEGES FOR ROLE app_migrator IN SCHEMA outbox GRANT SELECT, UPDATE, DELETE ON TABLES TO app_outbox_relay;
ALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA outbox GRANT SELECT, UPDATE, DELETE ON TABLES TO app_outbox_relay;
ALTER DEFAULT PRIVILEGES FOR ROLE app_migrator IN SCHEMA outbox GRANT SELECT ON TABLES TO app_backup;
ALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA outbox GRANT SELECT ON TABLES TO app_backup;
-- a function a migration creates is not callable by everyone by default
ALTER DEFAULT PRIVILEGES FOR ROLE app_migrator IN SCHEMA outbox REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA outbox REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;

-- The relay holds row locks for the length of one batch. A transaction left open longer is a stuck relay, not a
-- slow one: the server ends it. Statements are short: a claim reads an index, a mark writes a batch.
ALTER ROLE app_outbox_relay SET search_path = outbox;
ALTER ROLE app_outbox_relay SET statement_timeout = '10s';
ALTER ROLE app_outbox_relay SET lock_timeout = '2s';
ALTER ROLE app_outbox_relay SET idle_in_transaction_session_timeout = '60s';
