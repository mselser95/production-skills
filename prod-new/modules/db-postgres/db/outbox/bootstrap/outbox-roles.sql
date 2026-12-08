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
-- (A schema-level `ALTER DEFAULT PRIVILEGES ... REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC` does not remove the global default that
-- grants EXECUTE to PUBLIC, live-tested: the definer guard's own migration revokes it explicitly instead.)

-- The per-key locks are PostgreSQL advisory locks, and the built-in functions that take them are executable by every role: a role that can connect
-- (the writer's own, or any other) could take a key's lock around the outbox.lock_key wrapper (`pg_advisory_xact_lock(outbox.key_lock_id('k'))`, or the
-- hash guessed), hold it, block that key's writers (2 s lock_timeout, then a rolled-back business transaction) and make the relay report the key busy for
-- ever. Revoking the wrapper alone (migration 0003) hides nothing; THIS is the control. The sixteen functions that TAKE an advisory lock (the unlock
-- functions only release the caller's own) are revoked from PUBLIC in THIS database (functions of pg_catalog carry a per-database ACL; the revoke is
-- dumped by pg_dump, live case `pg_dump_schema_only_carries_the_advisory_lock_revoke`) and granted back to exactly the roles that need them: the relay
-- (the mark's try-lock and the promote trigger run as the role that marks), and the migrator (it owns the definer insert guard, takes the
-- migration runner's session lock, and repairs a key under its lock). Superusers are unaffected.
-- COST for the application: an application that uses advisory locks of its own in this database now needs its own grant on the function it uses
-- (`GRANT EXECUTE ON FUNCTION pg_catalog.pg_advisory_lock(bigint) TO app_rw`) and must keep its lock ids out of the outbox's id space (hashtextextended of a
-- key, 64 bits: unguessable by accident, not by intent). Advisory locks stay cooperative: a role you grant them to can stall a key.
REVOKE EXECUTE ON FUNCTION pg_catalog.pg_advisory_lock(bigint) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION pg_catalog.pg_advisory_lock(integer, integer) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION pg_catalog.pg_advisory_lock_shared(bigint) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION pg_catalog.pg_advisory_lock_shared(integer, integer) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION pg_catalog.pg_advisory_xact_lock(bigint) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION pg_catalog.pg_advisory_xact_lock(integer, integer) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION pg_catalog.pg_advisory_xact_lock_shared(bigint) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION pg_catalog.pg_advisory_xact_lock_shared(integer, integer) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION pg_catalog.pg_try_advisory_lock(bigint) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION pg_catalog.pg_try_advisory_lock(integer, integer) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION pg_catalog.pg_try_advisory_lock_shared(bigint) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION pg_catalog.pg_try_advisory_lock_shared(integer, integer) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION pg_catalog.pg_try_advisory_xact_lock(bigint) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION pg_catalog.pg_try_advisory_xact_lock(integer, integer) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION pg_catalog.pg_try_advisory_xact_lock_shared(bigint) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION pg_catalog.pg_try_advisory_xact_lock_shared(integer, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION pg_catalog.pg_advisory_xact_lock(bigint) TO app_outbox_relay;
GRANT EXECUTE ON FUNCTION pg_catalog.pg_try_advisory_xact_lock(bigint) TO app_outbox_relay;
GRANT EXECUTE ON FUNCTION pg_catalog.pg_advisory_xact_lock(bigint) TO app_migrator;
GRANT EXECUTE ON FUNCTION pg_catalog.pg_try_advisory_xact_lock(bigint) TO app_migrator;
GRANT EXECUTE ON FUNCTION pg_catalog.pg_advisory_lock(bigint) TO app_migrator;

-- The relay holds row locks for the length of one batch. A transaction left open longer is a stuck relay, not a
-- slow one: the server ends it. Statements are short: a claim reads an index, a mark writes a batch.
ALTER ROLE app_outbox_relay SET search_path = outbox;
ALTER ROLE app_outbox_relay SET statement_timeout = '10s';
ALTER ROLE app_outbox_relay SET lock_timeout = '2s';
ALTER ROLE app_outbox_relay SET idle_in_transaction_session_timeout = '60s';
