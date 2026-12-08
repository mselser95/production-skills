-- outbox-acl-check.sql - FAILS (psql exit 3, one line per violation naming the role and the function) when a role that can write the
-- outbox can also take an advisory lock it is not meant to. The per-key lock is only as private as these ACLs: bootstrap/outbox-roles.sql
-- revokes the built-in lock functions from PUBLIC and grants three of them to the relay and the migrator; if an operator applied the
-- migrations but not that bootstrap, if a later `GRANT ... TO PUBLIC` re-opened one, or if a role was added or given a membership that
-- carries the grant, nothing else notices. Run it after the migrations and after any change of roles or grants:
--
--   psql -X -v ON_ERROR_STOP=1 -f outbox/bootstrap/outbox-acl-check.sql        # any role that can read the catalogs
--   (optional: -v relay_role=NAME -v migrator_role=NAME when the roles are not app_outbox_relay / app_migrator)
--
-- What it asks the server, never a hand list of signatures that could miss an overload:
--   functions : every pg_catalog function whose name matches ^pg_(try_)?advisory_(xact_)?lock(_shared)?$ (pg_proc: every overload, any
--               future one too). These TAKE a lock. The unlock functions (^pg_advisory_unlock) only release the caller's own locks:
--               they are counted and listed, never a failure.
--   writers   : every non-superuser role that has INSERT, UPDATE, DELETE or TRUNCATE on any table of the `outbox` schema, INCLUDING through
--               membership (has_table_privilege follows inheritance), group roles and NOLOGIN roles included.
--   verdict   : has_function_privilege(writer, function, 'EXECUTE') is the effective right, inheritance and PUBLIC included. Allowed: the relay
--               may hold pg_advisory_xact_lock(bigint) and pg_try_advisory_xact_lock(bigint); the migrator those two and pg_advisory_lock(bigint)
--               (exactly what outbox-roles.sql grants). Everything else, for every writer, is a violation, and `via` says where it came from
--               (PUBLIC, a direct grant, or membership). Superusers cannot be limited by an ACL and are not reported.
-- It also FAILS when it checked nothing: fewer than 16 lock-taking functions found (a catalog rename would make it vacuous) or no writer found.
\set ON_ERROR_STOP on
\if :{?relay_role}
\else
\set relay_role app_outbox_relay
\endif
\if :{?migrator_role}
\else
\set migrator_role app_migrator
\endif

-- one read-only statement: no temp object (the migrator has no TEMP privilege), no write
WITH fns AS (
  SELECT p.oid, p.oid::regprocedure::text AS sig, coalesce(p.proacl, acldefault('f', p.proowner)) AS acl
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'pg_catalog' AND p.proname ~ '^pg_(try_)?advisory_(xact_)?lock(_shared)?$'
), writers AS (
  SELECT r.oid, r.rolname
    FROM pg_roles r
   WHERE NOT r.rolsuper
     AND EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                  WHERE n.nspname = 'outbox' AND c.relkind IN ('r', 'p')
                    AND has_table_privilege(r.oid, c.oid, 'INSERT,UPDATE,DELETE,TRUNCATE'))
), viol AS (
  SELECT w.rolname, f.sig,
         CASE WHEN EXISTS (SELECT 1 FROM aclexplode(f.acl) a WHERE a.grantee = 0 AND a.privilege_type = 'EXECUTE') THEN 'PUBLIC'
              WHEN EXISTS (SELECT 1 FROM aclexplode(f.acl) a WHERE a.grantee = w.oid AND a.privilege_type = 'EXECUTE') THEN 'a direct grant'
              ELSE 'membership of ' || coalesce((SELECT string_agg(g.rolname, ', ' ORDER BY g.rolname)
                                                   FROM aclexplode(f.acl) a JOIN pg_roles g ON g.oid = a.grantee
                                                  WHERE a.privilege_type = 'EXECUTE' AND pg_has_role(w.oid, g.oid, 'USAGE')), 'a role') END AS via
    FROM writers w CROSS JOIN fns f
   WHERE has_function_privilege(w.oid, f.oid, 'EXECUTE')
     AND NOT (w.rolname = :'relay_role' AND f.sig IN ('pg_advisory_xact_lock(bigint)', 'pg_try_advisory_xact_lock(bigint)'))
     AND NOT (w.rolname = :'migrator_role' AND f.sig IN ('pg_advisory_xact_lock(bigint)', 'pg_try_advisory_xact_lock(bigint)', 'pg_advisory_lock(bigint)'))
)
SELECT (SELECT count(*) FROM fns) AS nfns,
       (SELECT count(*) FROM writers) AS nwriters,
       (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'pg_catalog' AND p.proname ~ '^pg_(try_)?advisory_(xact_)?unlock(_shared|_all)?$') AS nunlock,
       (SELECT count(*) FROM viol) AS nviol,
       ((SELECT count(*) FROM viol) > 0) AS has_viol,
       ((SELECT count(*) FROM fns) < 16) AS too_few_fns,
       ((SELECT count(*) FROM writers) < 1) AS no_writer,
       ((SELECT count(*) FROM viol) = 0 AND (SELECT count(*) FROM fns) >= 16 AND (SELECT count(*) FROM writers) >= 1) AS passed,
       coalesce((SELECT string_agg(format('role %s can execute %s (via %s)', rolname, sig, via), E'\n' ORDER BY rolname, sig) FROM viol), '') AS lines
\gset

-- Only a positive `passed` ends the script with success. A psql meta-command that fails to evaluate (an \if that cannot read its value) is
-- treated as false and does NOT stop psql, so the default path below is the failure, never the other way round.
\if :passed
\echo outbox-acl-check: OK (:nwriters writer role(s) x :nfns lock-taking functions; :nunlock unlock functions only release the callers own locks)
\quit
\endif
\if :has_viol
\echo outbox-acl-check: FAILED, :nviol writer/function pair(s) can take an advisory lock they must not:
\echo :lines
\endif
\if :too_few_fns
\echo outbox-acl-check: FAILED, only :nfns lock-taking functions matched in pg_catalog (expected at least 16): the check would be vacuous
\endif
\if :no_writer
\echo outbox-acl-check: FAILED, no role can write the outbox schema (is it migrated? are the roles granted?): nothing was checked
\endif
-- a failure: a statement that errors, so that psql with ON_ERROR_STOP exits 3 and any wrapper sees a non-zero code
DO $obx$ BEGIN RAISE EXCEPTION 'outbox-acl-check failed (see the lines above)' USING ERRCODE = '42501'; END $obx$;
