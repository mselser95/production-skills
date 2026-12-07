-- roles.sql — the role split, schema, grants and per-role limits. Idempotent.
-- Run as the bootstrap superuser against the application database.
--
-- Passwords: NOT in this file and NEVER a literal in SQL text. 10-roles.sh pipes
-- them to this psql's stdin and `\password` below sends only the SCRAM-SHA-256
-- verifier (computed client-side by libpq). A cleartext `ALTER ROLE ... PASSWORD
-- 'x'` would be recorded by pg_stat_statements (track_utility) and survive into
-- the running server, readable by every pg_monitor member.
\set ON_ERROR_STOP on

-- Keep this session out of the logs and the statistics: no statement logging, do
-- not echo the failing statement on error, no pg_stat_statements tracking.
SET log_statement = 'none';
SET log_min_error_statement = 'panic';
SET log_min_duration_statement = -1;
SET pg_stat_statements.track = 'none';

SELECT current_database() AS db \gset

-- ---- roles ------------------------------------------------------------------
-- Create what is missing, then ALTER with the full attribute list so a re-run
-- also repairs drift.
SELECT format('CREATE ROLE %I', r)
  FROM unnest(ARRAY['app_owner', 'app_migrator', 'app_rw', 'app_ro', 'app_monitor', 'app_backup']) AS r
 WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r)
\gexec

-- owner: owns the schema and what is created as it; cannot log in.
ALTER ROLE app_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
-- migrator: DDL in the app schema, only for CI/deploy.
ALTER ROLE app_migrator LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS
  CONNECTION LIMIT 5;
-- app: DML only.
ALTER ROLE app_rw LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS
  CONNECTION LIMIT 50;
-- read-only.
ALTER ROLE app_ro LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS
  CONNECTION LIMIT 20;
-- monitoring: pg_monitor and nothing else.
ALTER ROLE app_monitor LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS
  CONNECTION LIMIT 5;
-- backup: SELECT on the application schemas for pg_dump and nothing else: no write, no DDL,
-- no REPLICATION (the hba file rejects replication for everyone), and NO predefined role
-- (pg_read_all_data would also read the system catalogs, pg_authid's verifiers included).
ALTER ROLE app_backup LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS
  CONNECTION LIMIT 2;

-- Passwords: stdin carries two lines per role (new + confirmation), in this order.
\password app_migrator
\password app_rw
\password app_ro
\password app_monitor
\password app_backup

-- Memberships. The migrator inherits the owner so it can `SET ROLE app_owner`
-- for owner-owned objects. Nobody else is a member of anything but the
-- monitor of pg_monitor.
GRANT app_owner TO app_migrator WITH INHERIT TRUE, SET TRUE;
GRANT pg_monitor TO app_monitor;

-- ---- database and schemas --------------------------------------------------
REVOKE ALL ON DATABASE :"db" FROM PUBLIC;
GRANT CONNECT ON DATABASE :"db" TO app_migrator, app_rw, app_ro, app_monitor, app_backup;
-- The other two databases: PUBLIC keeps CONNECT and TEMP on them by default, which
-- would let an application role connect and create temp tables there. The
-- superuser and the owner are unaffected. (Database ACLs are NOT copied by
-- CREATE DATABASE, so a database created later starts with PUBLIC CONNECT/TEMP
-- again; the CONTENTS of template1's public schema are copied.)
REVOKE ALL ON DATABASE postgres FROM PUBLIC;
REVOKE ALL ON DATABASE template1 FROM PUBLIC;

-- No object creation in public for anyone but its owner (no-op on a fresh 18
-- cluster, protective on a database cloned from an older template).
REVOKE CREATE ON SCHEMA public FROM PUBLIC;

CREATE SCHEMA IF NOT EXISTS app AUTHORIZATION app_owner;
ALTER SCHEMA app OWNER TO app_owner;
REVOKE ALL ON SCHEMA app FROM PUBLIC;
GRANT USAGE, CREATE ON SCHEMA app TO app_migrator;
GRANT USAGE ON SCHEMA app TO app_rw, app_ro, app_backup;
-- A dump needs USAGE on the schema, SELECT on every table and SELECT on every sequence (their values).
-- Idempotent repair for objects that already exist; later ones come from the default privileges below.
GRANT SELECT ON ALL TABLES IN SCHEMA app TO app_backup;
GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;

-- Tables and sequences created later by the migrator or the owner carry the
-- right grants without a per-migration GRANT.
ALTER DEFAULT PRIVILEGES FOR ROLE app_migrator IN SCHEMA app
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO app_rw;
ALTER DEFAULT PRIVILEGES FOR ROLE app_migrator IN SCHEMA app
  GRANT SELECT ON TABLES TO app_ro;
ALTER DEFAULT PRIVILEGES FOR ROLE app_migrator IN SCHEMA app
  GRANT USAGE, SELECT ON SEQUENCES TO app_rw;
ALTER DEFAULT PRIVILEGES FOR ROLE app_migrator IN SCHEMA app
  GRANT SELECT ON SEQUENCES TO app_ro;
ALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA app
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO app_rw;
ALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA app
  GRANT SELECT ON TABLES TO app_ro;
ALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA app
  GRANT USAGE, SELECT ON SEQUENCES TO app_rw;
ALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA app
  GRANT SELECT ON SEQUENCES TO app_ro;
ALTER DEFAULT PRIVILEGES FOR ROLE app_migrator IN SCHEMA app
  GRANT SELECT ON TABLES TO app_backup;
ALTER DEFAULT PRIVILEGES FOR ROLE app_migrator IN SCHEMA app
  GRANT SELECT ON SEQUENCES TO app_backup;
ALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA app
  GRANT SELECT ON TABLES TO app_backup;
ALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA app
  GRANT SELECT ON SEQUENCES TO app_backup;

-- ---- per-role settings: fixed search_path and timeouts ----------------------
-- app: short. A request that needs longer is a bug to see, not to wait out.
ALTER ROLE app_rw SET search_path = app;
ALTER ROLE app_rw SET statement_timeout = '5s';
ALTER ROLE app_rw SET lock_timeout = '2s';
ALTER ROLE app_rw SET idle_in_transaction_session_timeout = '10s';
-- read-only: reports may run longer than requests.
ALTER ROLE app_ro SET search_path = app;
ALTER ROLE app_ro SET statement_timeout = '30s';
ALTER ROLE app_ro SET lock_timeout = '2s';
ALTER ROLE app_ro SET idle_in_transaction_session_timeout = '30s';
-- migrator and owner: long statements (index builds, backfills), but a short
-- lock_timeout so a migration never queues behind traffic and blocks it.
ALTER ROLE app_migrator SET search_path = app;
ALTER ROLE app_migrator SET statement_timeout = '10min';
ALTER ROLE app_migrator SET lock_timeout = '5s';
ALTER ROLE app_migrator SET idle_in_transaction_session_timeout = '5min';
ALTER ROLE app_owner SET search_path = app;
ALTER ROLE app_owner SET statement_timeout = '10min';
ALTER ROLE app_owner SET lock_timeout = '5s';
ALTER ROLE app_owner SET idle_in_transaction_session_timeout = '5min';
-- monitoring: quick, and it reads public (where the statistics views live).
ALTER ROLE app_monitor SET search_path = public;
ALTER ROLE app_monitor SET statement_timeout = '5s';
ALTER ROLE app_monitor SET lock_timeout = '1s';
ALTER ROLE app_monitor SET idle_in_transaction_session_timeout = '10s';
-- backup: belt and braces. pg_dump sets statement_timeout, lock_timeout and
-- idle_in_transaction_session_timeout to 0 itself at session start and waits for table locks
-- with --lock-wait-timeout=60s (backup.sh); these role settings cover the other sessions
-- the role opens (psql, pg_restore --list tooling) and are asserted live (a 5.5 s statement
-- outlives the app limits). The role has no write grant: an unlimited session can hold a snapshot
-- (vacuum is held back while it runs, and the PostgresLongRunningTransaction alert can
-- fire) but can change nothing. Set on no role: transaction_timeout (it would cap a
-- whole migration or dump) and idle_session_timeout (kills pooled connections; no
-- pooler ships).
ALTER ROLE app_backup SET search_path = public;
ALTER ROLE app_backup SET statement_timeout = 0;
ALTER ROLE app_backup SET lock_timeout = 0;
ALTER ROLE app_backup SET idle_in_transaction_session_timeout = 0;
