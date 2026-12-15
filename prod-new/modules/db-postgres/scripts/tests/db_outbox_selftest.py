#!/usr/bin/env python3
"""db_outbox_selftest.py - hermetic selftest of the transactional outbox overlay (driven by db-outbox-selftest.sh).

No Docker, no network, no database. It covers, in this order:
  1. the check on the real tree: clean;
  2. one MUTATION per rule of db_outbox_check.py (and several per rule where a rule has several clauses): the guarded
     thing is broken in a scratch copy, the edit is asserted APPLIED (it must change exactly the text it names), the
     check must exit 1 with the rule's name and message. Every mutation is judged against an UNMUTATED copy placed the
     same way, which must be green first (a control that is red makes the whole suite red);
  3. HONEST VARIANTS: ordinary, correct changes (reordered columns, reformatted SQL, a new migration, a new alert, a
     tuned storage option, quoted names, ...) must stay GREEN. A tightened rule that rejects correct code is the failure
     eight check PRs had to be reworked for;
  4. the behaviour mutants of the relay (mutants.py): each must apply exactly once, turn the static check red under its
     rule, and each cell it names must exist in live_test.py; `mark-before-publish` also turns the hermetic model test red;
  5. unit cases of the shared SQL reader (sqlclass.py) and of the runner's refusals (migrate.py) that need no server;
  6. the psql session wrapper against a stand-in process (a late error is detected, a hang times out);
  7. the relay's hermetic model tests (13 cases, one fixture each) and `promtool` on the alert tests when it is on PATH.
Final line: `N ok, M failed[, K skipped]`; exit 1 if any failed.
"""
import concurrent.futures
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPTS = os.path.abspath(os.path.join(HERE, ".."))
MOD = os.path.abspath(os.path.join(SCRIPTS, ".."))
DB = os.path.join(MOD, "db")
CHECK = os.path.join(SCRIPTS, "db_outbox_check.py")
sys.path.insert(0, os.path.join(DB, "py"))
import sqlclass as S  # noqa: E402

OK = BAD = SKIP = 0
LINES = []


def say(kind, name, why=""):
    global OK, BAD, SKIP
    if kind == "ok":
        OK += 1
        LINES.append("ok   " + name)
    elif kind == "skip":
        SKIP += 1
        LINES.append("SKIP " + name + (" (%s)" % why if why else ""))
    else:
        BAD += 1
        LINES.append("FAIL %s%s" % (name, (" (%s)" % why) if why else ""))


tmp = tempfile.mkdtemp(prefix="dbobx-selftest.")
base = os.path.join(tmp, "base")
shutil.copytree(DB, os.path.join(base, "db"), ignore=shutil.ignore_patterns("__pycache__", "secrets"))
os.makedirs(os.path.join(base, "db", "secrets"))
shutil.copy(os.path.join(DB, "secrets", "db_outbox_relay_password.example"), os.path.join(base, "db", "secrets"))


def run_check(dbdir, timeout=60):
    p = subprocess.run([sys.executable, "-B", "-I", CHECK, "--db-dir", dbdir], capture_output=True, text=True, timeout=timeout)
    return p.returncode, p.stdout + p.stderr


def prepare(case, edits):
    """a fresh copy of the base tree with the edits applied; returns (dbdir, error). Each (file, old, new): old must occur exactly once."""
    d = os.path.join(tmp, case)
    shutil.copytree(base, d)
    for e in edits:
        rel, old, new = e[0], e[1], e[2]
        p = os.path.join(d, "db", rel)
        if old is None:                     # write / replace a whole file
            os.makedirs(os.path.dirname(p), exist_ok=True)
            with open(p, "w") as f:
                f.write(new)
            continue
        if new is None:
            os.unlink(p)
            continue
        with open(p) as f:
            s = f.read()
        if s.count(old) != 1:
            return None, "the mutation did not apply: %r occurs %d times in %s" % (old[:60], s.count(old), rel)
        with open(p, "w") as f:
            f.write(s.replace(old, new))
    return os.path.join(d, "db"), None


MIG1, MIG2 = "outbox/migrations/0001_outbox.sql", "outbox/migrations/0002_outbox_guards.sql"
ROLES, LEDGER, RELAY, CLIENT = "outbox/bootstrap/outbox-roles.sql", "outbox/bootstrap/15-ledger.sql", "outbox/relay/relay.py", "outbox/CLIENT.md"
ACLC = "outbox/bootstrap/outbox-acl-check.sql"
RULES, TESTS, RUNBOOK, REQ = ("observability/alerts/outbox.rules.yml", "observability/alerts/outbox.rules.test.yml",
                              "outbox/observability/RUNBOOK.md", "outbox/observability/required-metrics.txt")
COMPOSE = "compose.outbox.yml"

# (name, edits, expected rule, expected message fragment)
MUT = [
    ("mig: a gap in the numbering", [(MIG2, "", None), ("outbox/migrations/0005_x.sql", None, "CREATE TABLE outbox.x (a int);\n")], "MIG-FILES", "contiguous"),
    ("mig: a GRANT in a migration", [(MIG1, "ALTER TABLE outbox.outbox SET (", "GRANT SELECT ON outbox.outbox TO app_ro;\nALTER TABLE outbox.outbox SET (")], "MIG-FILES", "GRANT"),
    ("mig: a DROP in a migration", [(MIG2, "CREATE FUNCTION outbox.guard_insert", "DROP TABLE outbox.nothing;\nCREATE FUNCTION outbox.guard_insert")], "MIG-FILES", "DROP"),
    ("mig: transaction control in a migration", [(MIG2, "CREATE FUNCTION outbox.guard_insert", "BEGIN;\nCREATE FUNCTION outbox.guard_insert")], "MIG-FILES", "transaction control"),
    ("mig: a psql meta-command smuggled in", [(MIG2, "CREATE FUNCTION outbox.guard_insert", "\\! echo pwned\nCREATE FUNCTION outbox.guard_insert")], "MIG-FILES", "meta-command"),
    ("mig: CREATE INDEX CONCURRENTLY", [(MIG1, "CREATE INDEX outbox_head_idx ON", "CREATE INDEX CONCURRENTLY outbox_head_idx ON")], "MIG-FILES", "CONCURRENTLY"),
    ("table: txid column dropped", [(MIG1, "  txid            xid8        NOT NULL DEFAULT pg_current_xact_id(),\n", "")], "TABLE", "column txid is missing"),
    ("table: txid is not xid8", [(MIG1, "txid            xid8        NOT NULL", "txid            bigint      NOT NULL")], "TABLE", "column txid must be XID8"),
    ("table: id is not a generated identity", [(MIG1, "GENERATED ALWAYS AS IDENTITY PRIMARY KEY", "PRIMARY KEY")], "TABLE", "column id lacks GENERATED"),
    ("table: published_at NOT NULL", [(MIG1, "  published_at    timestamptz,\n", "  published_at    timestamptz NOT NULL,\n")], "TABLE", "published_at must be nullable"),
    ("table: seq may be NULL", [(MIG1, "seq             bigint      NOT NULL CHECK", "seq             bigint      CHECK")], "TABLE", "column seq must be NOT NULL"),
    ("table: UNIQUE (key, seq) dropped", [(MIG1, "  CONSTRAINT outbox_key_seq_key UNIQUE (key, seq),\n", "")], "TABLE", "UNIQUE (key, seq)"),
    ("table: UNIQUE (dedup_key) dropped", [(MIG1, "  CONSTRAINT outbox_dedup_key_key UNIQUE (dedup_key),\n", "")], "TABLE", "UNIQUE (dedup_key)"),
    ("table: the payload cap dropped", [(MIG1, "  CONSTRAINT outbox_key_seq_key UNIQUE (key, seq),\n  CONSTRAINT outbox_payload_size CHECK (octet_length(payload::text) <= 262144)\n", "  CONSTRAINT outbox_key_seq_key UNIQUE (key, seq)\n")], "TABLE", "no CHECK caps"),
    ("table: the head flag dropped", [(MIG1, "  head            boolean     NOT NULL DEFAULT false,\n", "")], "TABLE", "column head is missing"),
    ("table: an unexpected column", [(MIG1, "  last_error      text,\n", "  last_error      text,\n  extra           text,\n")], "TABLE", "unexpected columns"),
    ("index: the poll index is not partial on head", [(MIG1, "CREATE INDEX outbox_head_idx ON outbox.outbox (txid, id) WHERE published_at IS NULL AND head AND status = 'pending';", "CREATE INDEX outbox_head_idx ON outbox.outbox (txid, id) WHERE published_at IS NULL;")], "INDEX", "poll over heads"),
    ("index: the head-of-line index dropped", [(MIG1, "CREATE INDEX outbox_pending_key_idx ON outbox.outbox (key, seq) WHERE published_at IS NULL;\n", "")], "INDEX", "(key, seq)"),
    ("index: the cleanup index dropped", [(MIG1, "CREATE INDEX outbox_published_idx ON outbox.outbox (published_at) WHERE published_at IS NOT NULL;\n", "")], "INDEX", "(published_at) WHERE published_at is not null"),
    ("vacuum: scale factor back to the default", [(MIG1, "autovacuum_vacuum_scale_factor = 0.01", "autovacuum_vacuum_scale_factor = 0.2")], "VACUUM", "above 0.05"),
    ("vacuum: the threshold option dropped", [(MIG1, "  autovacuum_vacuum_threshold = 1000,\n", "")], "VACUUM", "autovacuum_vacuum_threshold is missing"),
    ("guards: the update function stops comparing headers", [(MIG2, "OR NEW.headers IS DISTINCT FROM OLD.headers OR NEW.dedup_key", "OR NEW.dedup_key")], "GUARDS", "compares"),
    ("guards: the update function compares a bookkeeping column", [(MIG2, "OR NEW.created_at IS DISTINCT FROM OLD.created_at\n", "OR NEW.created_at IS DISTINCT FROM OLD.created_at OR NEW.attempts IS DISTINCT FROM OLD.attempts\n")], "GUARDS", "compares"),
    ("guards: the insert function stops forcing published_at", [(MIG2, "  NEW.published_at := NULL;\n", "")], "GUARDS", "guard_insert must force"),
    ("guards: the insert guard is no longer SECURITY DEFINER", [(MIG2, "LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $fn$\nBEGIN\n  PERFORM", "LANGUAGE plpgsql AS $fn$\nBEGIN\n  PERFORM")], "GUARDS", "SECURITY DEFINER"),
    ("mig: SECURITY DEFINER with a writable search_path", [(MIG2, "SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS", "SECURITY DEFINER AS")], "MIG-FILES", "exactly one `SET search_path"),
    ("guards: the isolation refusal dropped", [(MIG2, "IF current_setting('transaction_isolation') <> 'read committed' THEN", "IF false THEN")], "GUARDS", "isolation level"),
    ("guards: head no longer set at insert", [(MIG2, "  NEW.head := NOT EXISTS (SELECT 1 FROM outbox.outbox AS u WHERE u.key = NEW.key AND u.published_at IS NULL);\n", "")], "GUARDS", "guard_insert must force"),
    ("guards: the promotion stops taking the key lock (the lost-promotion race)", [(MIG2, "  PERFORM outbox.lock_key(NEW.key);\n  UPDATE outbox.outbox SET head = true", "  UPDATE outbox.outbox SET head = true")], "GUARDS", "FIRST"),
    ("guards: any role may set head directly", [(MIG2, "IF NEW.head IS DISTINCT FROM OLD.head AND pg_trigger_depth() < 2 AND NOT pg_has_role(current_user, 'app_owner', 'member') THEN", "IF false THEN")], "GUARDS", "refuse a direct change of head"),
    ("guards: the key lock derivation drifts in the helper", [(MIG2, "SELECT pg_advisory_xact_lock(outbox.key_lock_id(k))", "SELECT pg_advisory_xact_lock(hashtextextended(k, 1))")], "GUARDS", "one derivation of the key lock"),
    ("index: the one-head unique index dropped", [(MIG1, "CREATE UNIQUE INDEX outbox_one_head_idx ON outbox.outbox (key) WHERE head AND published_at IS NULL;\n", "")], "INDEX", "two heads"),
    ("index: the one-head index is not unique", [(MIG1, "CREATE UNIQUE INDEX outbox_one_head_idx", "CREATE INDEX outbox_one_head_idx")], "INDEX", "two heads"),
    ("relay-sql: the mark does not try the key lock", [(RELAY, "WHERE outbox.try_lock_key(b.key);", "WHERE true;")], "RELAY-SQL", "try_lock_key(b.key)"),
    ("relay-flow: the mark before the lock", [(RELAY, "self.s.query(LOCK_SQL.format(", "self.s.query(MARK_SQL.format(")], "RELAY-FLOW", "key locks (LOCK_SQL)"),
    ("mig: an overload of the definer guard", [("outbox/migrations/0004_ovl.sql", None, "CREATE FUNCTION outbox.guard_insert(i integer) RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $fn$ BEGIN RETURN NULL; END $fn$;\n")], "MIG-FILES", "no arguments"),
    ("guards: the promote trigger dropped", [(MIG2, "CREATE TRIGGER outbox_promote_head AFTER UPDATE OF published_at ON outbox.outbox\n  FOR EACH ROW WHEN (OLD.published_at IS NULL AND NEW.published_at IS NOT NULL) EXECUTE FUNCTION outbox.promote_head();\n", "")], "GUARDS", "promote_head"),
    ("guards: the promote function picks the wrong row", [(MIG2, "ORDER BY n.seq LIMIT 1", "ORDER BY n.seq DESC LIMIT 1")], "GUARDS", "promote_head must take"),
    ("guards: the definer guard is executable by PUBLIC (the REVOKE dropped)", [(MIG2, "REVOKE EXECUTE ON FUNCTION outbox.guard_insert() FROM PUBLIC;\n", "")], "GUARDS", "REVOKE EXECUTE ON FUNCTION outbox.guard_insert"),
    ("mig: a REVOKE of something else", [(MIG2, "REVOKE EXECUTE ON FUNCTION outbox.guard_insert() FROM PUBLIC;", "REVOKE ALL ON TABLE outbox.outbox FROM app_rw;")], "MIG-FILES", "REVOKE"),
    ("mig: a definer function that is not the allowlisted guard", [("outbox/migrations/0004_def.sql", None, "CREATE FUNCTION outbox.other() RETURNS int LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$ SELECT 1 $$;\n")], "MIG-FILES", "SECURITY DEFINER is allowed only for"),
    ("mig: the guard's search_path widened to public", [(MIG2, "SET search_path = pg_catalog, pg_temp AS $fn$\nBEGIN\n  PERFORM", "SET search_path = pg_catalog, public AS $fn$\nBEGIN\n  PERFORM")], "MIG-FILES", "exactly one `SET search_path"),
    ("mig: the guard body single-quoted", [("outbox/migrations/0004_sq.sql", None, "CREATE OR REPLACE FUNCTION outbox.guard_insert() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS 'BEGIN RETURN NEW; END';\n")], "MIG-FILES", "dollar-quoted"),
    ("guards: the insert guard stops serialising a key", [(MIG2, "  PERFORM outbox.lock_key(NEW.key);\n  IF NEW.seq <=", "  IF NEW.seq <=")], "GUARDS", "outbox.lock_key(NEW.key)"),
    ("guards: the insert guard stops refusing a low seq", [(MIG2, "IF NEW.seq <= (SELECT max(o.seq)", "IF NEW.seq < 0 AND NEW.seq <= (SELECT max(o.seq)")], "GUARDS", "not above"),
    ("guards: the delete trigger dropped", [(MIG2, "CREATE TRIGGER outbox_guard_delete BEFORE DELETE ON outbox.outbox\n  FOR EACH ROW EXECUTE FUNCTION outbox.guard_delete();\n", "")], "GUARDS", "BEFORE DELETE"),
    ("guards: the delete function refuses the wrong rows", [(MIG2, "IF OLD.published_at IS NULL THEN", "IF OLD.published_at IS NOT NULL THEN")], "GUARDS", "guard_delete must RAISE"),
    ("guards: the update trigger is AFTER", [(MIG2, "CREATE TRIGGER outbox_guard_update BEFORE UPDATE", "CREATE TRIGGER outbox_guard_update AFTER UPDATE")], "GUARDS", "BEFORE UPDATE"),
    ("roles: one built-in advisory lock signature is not revoked", [(ROLES, "REVOKE EXECUTE ON FUNCTION pg_catalog.pg_try_advisory_lock_shared(integer, integer) FROM PUBLIC;\n", "")], "ROLES", "all 16 built-in advisory lock functions"),
    ("roles: the writer is granted the built-in advisory lock", [(ROLES, "GRANT EXECUTE ON FUNCTION pg_catalog.pg_advisory_xact_lock(bigint) TO app_outbox_relay;\n", "GRANT EXECUTE ON FUNCTION pg_catalog.pg_advisory_xact_lock(bigint) TO app_outbox_relay;\nGRANT EXECUTE ON FUNCTION pg_catalog.pg_advisory_xact_lock(bigint) TO app_rw;\n")], "ROLES", "granted to exactly the relay"),
    ("roles: the writer may also UPDATE", [(ROLES, "FOR ROLE app_migrator IN SCHEMA outbox GRANT INSERT ON TABLES TO app_rw;", "FOR ROLE app_migrator IN SCHEMA outbox GRANT INSERT, UPDATE ON TABLES TO app_rw;")], "ROLES", "for app_rw must be exactly ['INSERT']"),
    ("roles: the relay may also INSERT", [(ROLES, "FOR ROLE app_migrator IN SCHEMA outbox GRANT SELECT, UPDATE, DELETE ON TABLES TO app_outbox_relay;", "FOR ROLE app_migrator IN SCHEMA outbox GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO app_outbox_relay;")], "ROLES", "for app_outbox_relay must be exactly"),
    ("roles: the relay gets ALL", [(ROLES, "FOR ROLE app_owner IN SCHEMA outbox GRANT SELECT, UPDATE, DELETE ON TABLES TO app_outbox_relay;", "FOR ROLE app_owner IN SCHEMA outbox GRANT ALL ON TABLES TO app_outbox_relay;")], "ROLES", "created by app_owner for app_outbox_relay"),
    ("roles: the read-only role may read the outbox", [(ROLES, "-- (A schema-level", "ALTER DEFAULT PRIVILEGES FOR ROLE app_migrator IN SCHEMA outbox GRANT SELECT ON TABLES TO app_ro;\n-- a function a migration creates")], "ROLES", "also reach"),
    ("roles: PUBLIC may read the outbox", [(ROLES, "-- (A schema-level", "ALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA outbox GRANT SELECT ON TABLES TO PUBLIC;\n-- a function a migration creates")], "ROLES", "also reach"),
    ("roles: PUBLIC keeps the schema", [(ROLES, "REVOKE ALL ON SCHEMA outbox FROM PUBLIC;\n", "")], "ROLES", "REVOKE ALL ON SCHEMA outbox FROM PUBLIC is missing"),
    ("roles: the relay becomes a superuser", [(ROLES, "ALTER ROLE app_outbox_relay LOGIN NOSUPERUSER", "ALTER ROLE app_outbox_relay LOGIN SUPERUSER")], "ROLES", "the relay role must be exactly"),
    ("roles: the relay reaches the app schema", [(ROLES, "-- (A schema-level", "GRANT USAGE ON SCHEMA app TO app_outbox_relay;\n-- a function a migration creates")], "ROLES", "unexpected GRANT on schema app"),
    ("roles: the read-only role has the schema", [(ROLES, "GRANT USAGE ON SCHEMA outbox TO app_rw, app_outbox_relay, app_backup;", "GRANT USAGE ON SCHEMA outbox TO app_rw, app_outbox_relay, app_backup, app_ro;")], "ROLES", "app_ro is granted on schema outbox"),
    ("roles: the writer may CREATE in the schema", [(ROLES, "GRANT USAGE ON SCHEMA outbox TO app_rw, app_outbox_relay, app_backup;", "GRANT USAGE ON SCHEMA outbox TO app_rw, app_outbox_relay, app_backup;\nGRANT CREATE ON SCHEMA outbox TO app_rw;")], "ROLES", "only app_migrator may CREATE"),
    ("ledger: the migrator may INSERT into the ledger", [(LEDGER, "GRANT SELECT ON app_meta.schema_migrations TO app_migrator, app_backup;", "GRANT SELECT, INSERT ON app_meta.schema_migrations TO app_migrator, app_backup;")], "LEDGER", "may hold only SELECT"),
    ("ledger: the record function is not SECURITY DEFINER", [(LEDGER, "LANGUAGE plpgsql SECURITY DEFINER SET search_path", "LANGUAGE plpgsql SET search_path")], "LEDGER", "SECURITY DEFINER"),
    ("ledger: the record function does not pin search_path", [(LEDGER, "SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS", "SECURITY DEFINER AS")], "LEDGER", "pin SET search_path"),
    ("ledger: EXECUTE goes to the app role too", [(LEDGER, "text, text) TO app_migrator;", "text, text) TO app_migrator, app_rw;")], "LEDGER", "EXECUTE on record_migration must go to app_migrator only"),
    ("ledger: the table belongs to the migrator", [(LEDGER, "ALTER TABLE app_meta.schema_migrations OWNER TO app_ledger;", "ALTER TABLE app_meta.schema_migrations OWNER TO app_migrator;")], "LEDGER", "not owned by app_ledger"),
    ("relay-sql: SKIP LOCKED removed", [(RELAY, "FOR UPDATE OF o SKIP LOCKED;", "FOR UPDATE OF o;")], "RELAY-SQL", "FOR UPDATE OF o SKIP LOCKED"),
    ("relay-sql: the published predicate dropped from the claim", [(RELAY, "WHERE o.published_at IS NULL\n  AND o.head", "WHERE o.head")], "RELAY-SQL", "o.published_at is null"),
    ("relay-sql: the pending status predicate dropped", [(RELAY, "  AND o.status = 'pending'\n", "")], "RELAY-SQL", "o.status='pending'"),
    ("relay-sql: the due-time predicate dropped", [(RELAY, "  AND o.next_attempt_at <= now()\n", "")], "RELAY-SQL", "next_attempt_at"),
    ("relay-sql: the horizon predicate dropped", [(RELAY, "  AND o.txid < pg_snapshot_xmin(pg_current_snapshot())\n", "")], "RELAY-SQL", "pg_snapshot_xmin"),
    ("relay-sql: the claim reads rows without the head flag", [(RELAY, "  AND o.head\n", "")], "RELAY-SQL", "o.head"),
    ("relay-sql: the claim walks keys through a CTE (O(keys) per claim)", [(RELAY, 'CLAIM_SQL = """SELECT json_build_object', 'CLAIM_SQL = """WITH RECURSIVE heads (key) AS (SELECT 1) SELECT json_build_object')], "RELAY-SQL", "must read the table directly"),
    ("relay-sql: the claim joins another source", [(RELAY, "FROM outbox.outbox AS o\nWHERE o.published_at IS NULL\n  AND o.head", "FROM outbox.outbox AS o JOIN outbox.outbox AS q ON q.id = o.id\nWHERE o.published_at IS NULL\n  AND o.head")], "RELAY-SQL", "must read the table directly"),
    ("relay-sql: ORDER BY id alone", [(RELAY, "ORDER BY o.txid, o.id\nLIMIT", "ORDER BY o.id\nLIMIT")], "RELAY-SQL", "ORDER BY o.txid, o.id"),
    ("relay-sql: the claim has no LIMIT", [(RELAY, "LIMIT {limit}\nFOR UPDATE OF o", "FOR UPDATE OF o")], "RELAY-SQL", "no LIMIT"),
    ("relay-sql: the mark also rewrites the payload", [(RELAY, "UPDATE outbox.outbox SET published_at = now()\n", "UPDATE outbox.outbox SET published_at = now(), payload = '{}'\n")], "RELAY-SQL", "MARK_SQL may set exactly"),
    ("relay-sql: the mark may touch a published row", [(RELAY, "WHERE id = ANY(ARRAY[{ids}]::bigint[]) AND published_at IS NULL;", "WHERE id = ANY(ARRAY[{ids}]::bigint[]);")], "RELAY-SQL", "MARK_SQL must guard"),
    ("relay-sql: the failure update may touch a published row", [(RELAY, "WHERE id = {id} AND published_at IS NULL;", "WHERE id = {id};")], "RELAY-SQL", "FAIL_SQL must guard"),
    ("relay-sql: the cleanup drops its outer published predicate", [(RELAY, "\n  AND published_at IS NOT NULL\nRETURNING 1;", "\nRETURNING 1;")], "RELAY-SQL", "the cleanup's own WHERE lacks"),
    ("relay-sql: the cleanup ages by created_at", [(RELAY, "WHERE d.published_at IS NOT NULL AND d.published_at < now()", "WHERE d.created_at < now()")], "RELAY-SQL", "subselect must hold"),
    ("relay-sql: the cleanup has no LIMIT", [(RELAY, "ORDER BY d.published_at LIMIT {limit} FOR UPDATE SKIP LOCKED)", "ORDER BY d.published_at FOR UPDATE SKIP LOCKED)")], "RELAY-SQL", "no LIMIT"),
    ("relay-sql: the cleanup is not skip-locked", [(RELAY, "LIMIT {limit} FOR UPDATE SKIP LOCKED)", "LIMIT {limit} FOR UPDATE)")], "RELAY-SQL", "FOR UPDATE SKIP LOCKED"),
    ("relay-flow: mark before publish", [(RELAY, "        rows = self.store.claim(self.batch)\n        try:\n", "        rows = self.store.claim(self.batch)\n        self.store.finish([r[\"id\"] for r in rows], [], self.max_attempts, self.backoff)\n        try:\n")], "RELAY-FLOW", "exactly one store.finish"),
    ("relay-flow: the mark moved above the publish loop", [(RELAY, "            ok, failed, parked = [], [], set()\n", "            self.store.finish([], [], self.max_attempts, self.backoff)\n            ok, failed, parked = [], [], set()\n")], "RELAY-FLOW", "exactly one store.finish"),
    ("relay-flow: no rollback on BaseException", [(RELAY, "        except BaseException:\n            self.store.rollback()", "        except KeyError:\n            self.store.rollback()")], "RELAY-FLOW", "roll back on BaseException"),
    ("client: the example has no outbox INSERT", [(CLIENT, "INSERT INTO outbox.outbox (key, seq, topic, event_type, payload, dedup_key)", "INSERT INTO app.audit (key, seq, topic, event_type, payload, dedup_key)")], "CLIENT", "BOTH a business write"),
    ("client: the example sets a bookkeeping column", [(CLIENT, "(key, seq, topic, event_type, payload, dedup_key)\nVALUES ('order:42'", "(key, seq, topic, event_type, payload, dedup_key, published_at)\nVALUES ('order:42'")], "CLIENT", "bookkeeping columns"),
    ("client: the example is not in a transaction", [(CLIENT, "```sql\nBEGIN;\n-- 1.", "```sql\n-- 1.")], "CLIENT", "BOTH a business write"),
    ("claims: README loses the required sentence", [("outbox/README.md", "Publish order across rows is NOT monotone", "Publish order is whatever")], "CLAIMS", "must state"),
    ("claims: README promises a monotone order again", [("outbox/README.md", "eligibility, not a publish order", "monotone (txid, id) publish order")], "CLAIMS", "promises a monotone"),
    ("aclcheck: the check file is gone", [(ACLC, "x", None)], "ACLCHECK", "is missing"),
    ("aclcheck: the lock functions are searched by a narrower name (overloads and variants missed)", [(ACLC, "p.proname ~ '^pg_(try_)?advisory_(xact_)?lock(_shared)?$'", "p.proname ~ '^pg_advisory_xact_lock$'")], "ACLCHECK", "by the name pattern"),
    ("aclcheck: the verdict ignores inheritance (direct ACL entries only)", [(ACLC, "has_function_privilege(w.oid, f.oid, 'EXECUTE')", "EXISTS (SELECT 1 FROM aclexplode(f.acl) x WHERE x.grantee IN (0, w.oid))")], "ACLCHECK", "has_function_privilege"),
    ("aclcheck: superusers are reported (they can never pass)", [(ACLC, "WHERE NOT r.rolsuper AND r.rolname", "WHERE r.rolname")], "ACLCHECK", "non-superuser, non-pg_"),
    ("aclcheck: only roles that can WRITE the outbox are examined (a read-only role holding a lock function passes)", [(ACLC, "     AND (EXISTS (SELECT 1 FROM pg_roles u WHERE u.rolcanlogin AND NOT u.rolsuper AND has_database_privilege(u.oid, current_database(), 'CONNECT')\n                     AND (u.oid = r.oid OR pg_has_role(u.oid, r.oid, 'SET')))\n          OR EXISTS", "     AND (EXISTS")], "ACLCHECK", "non-superuser, non-pg_"),
    ("aclcheck: only login roles are examined (a group reachable by SET ROLE holding a function passes)", [(ACLC, "AND (u.oid = r.oid OR pg_has_role(u.oid, r.oid, 'SET'))", "AND u.oid = r.oid")], "ACLCHECK", "non-superuser, non-pg_"),
    ("aclcheck: column-level INSERT/UPDATE is not a write", [(ACLC, " OR has_any_column_privilege(r.oid, c.oid, 'INSERT,UPDATE')", "")], "ACLCHECK", "non-superuser, non-pg_"),
    ("aclcheck: the designed holders are skipped silently", [(ACLC, "may execute %s (allowed by design)", "may execute %s")], "ACLCHECK", "allowed by design"),
    ("aclcheck: the relay is also allowed an unlock-shared lock (a wider allow list)", [(ACLC, "'pg_try_advisory_xact_lock(bigint)'))\n          OR (w.rolname = :'migrator_role'", "'pg_try_advisory_xact_lock(bigint)', 'pg_advisory_lock_shared(bigint)'))\n          OR (w.rolname = :'migrator_role'")], "ACLCHECK", "relay must be allowed exactly"),
    ("aclcheck: a hand-written signature list of what to check", [(ACLC, "-- one read-only statement", "-- one read-only statement\nSELECT 'pg_advisory_lock_shared(bigint)';\n-- one read-only statement")], "ACLCHECK", "signature literals"),
    ("aclcheck: no minimum of functions (a renamed catalog makes it vacuous)", [(ACLC, "(SELECT count(*) FROM fns) >= 16", "(SELECT count(*) FROM fns) >= 0")], "ACLCHECK", "fewer than 16"),
    ("aclcheck: no role is not a failure", [(ACLC, "(SELECT count(*) FROM roles) >= 1", "(SELECT count(*) FROM roles) >= 0")], "ACLCHECK", "no role"),
    ("aclcheck: the script no longer ends in a failing statement", [(ACLC, "DO $obx$ BEGIN RAISE EXCEPTION 'outbox-acl-check failed (see the lines above)' USING ERRCODE = '42501'; END $obx$;\n", "SELECT 1;\n")], "ACLCHECK", "END in a failing statement"),
    ("aclcheck: success no longer requires `passed`", [(ACLC, "\\if :passed", "\\if :nfns")], "ACLCHECK", "only a positive"),
    ("aclcheck: the README does not mention it", [("outbox/README.md", "outbox/bootstrap/outbox-acl-check.sql", "the acl check")], "ACLCHECK", "must tell an operator"),
    ("aclcheck: no live case runs it", [("outbox/relay/live_test.py", "def the_acl_check_passes_after_the_bootstrap", "def the_acl_x_passes_after_the_bootstrap")], "ACLCHECK", "no live case"),
    ("claims: relay.py promises it again", [(RELAY, "NOT a publish order", "non-decreasing (txid, id) order")], "CLAIMS", "promises a monotone"),
    ("claims: CLIENT.md drops the high-water-mark warning", [(CLIENT, "keep **no high-water mark** on", "keep a mark on")], "CLAIMS", "high-water mark"),
    ("guards: a later migration redefines guard_update weaker (the LAST definition is judged)", [("outbox/migrations/0004_weaker.sql", None, "CREATE OR REPLACE FUNCTION outbox.guard_update() RETURNS trigger LANGUAGE plpgsql AS $fn$\nBEGIN\n  IF NEW.id IS DISTINCT FROM OLD.id THEN\n    RAISE EXCEPTION 'x';\n  END IF;\n  RETURN NEW;\nEND\n$fn$;\n")], "GUARDS", "guard_update must compare"),
    ("compose: the overlay publishes a port", [(COMPOSE, "  db:\n", "  db:\n    ports: [\"5432:5432\"]\n")], "COMPOSE", "may only gain"),
    ("compose: the secret is not mounted", [(COMPOSE, "    secrets:\n      - db_outbox_relay_password\n", "")], "COMPOSE", "gain exactly the secret"),
    ("compose: a bootstrap mount is writable", [(COMPOSE, "./outbox/bootstrap:/bootstrap-outbox:ro", "./outbox/bootstrap:/bootstrap-outbox:rw")], "COMPOSE", "read-only outbox bootstrap mounts"),
    ("compose: the placeholder secret is missing", [("secrets/db_outbox_relay_password.example", "x", None)], "COMPOSE", "placeholder"),
    ("obs: an alert without a runbook", [(RULES, '          runbook: "db/outbox/observability/RUNBOOK.md#outboxlaghigh"\n', "")], "OBS", "annotation runbook is missing"),
    ("obs: a runbook heading renamed", [(RUNBOOK, "## OutboxLagHigh", "## Something else")], "OBS", "is not a heading"),
    ("obs: a case with an omitted exp_alerts", [(TESTS, "      - {eval_time: 15m, alertname: OutboxLagHigh, exp_alerts: []}\n", "      - {eval_time: 15m, alertname: OutboxLagHigh}\n")], "OBS", "undeclared"),
    ("obs: a case with a null exp_alerts", [(TESTS, "      - {eval_time: 15m, alertname: OutboxLagHigh, exp_alerts: []}\n", "      - {eval_time: 15m, alertname: OutboxLagHigh, exp_alerts: }\n")], "OBS", "undeclared"),
    ("obs: an alert without a quiet case", [(TESTS, "      - {eval_time: 8m, alertname: OutboxBacklogHigh, exp_alerts: []}\n", ""), (TESTS, "      - {eval_time: 15m, alertname: OutboxBacklogHigh, exp_alerts: []}\n", "")], "OBS", "alert OutboxBacklogHigh has no QUIET case"),
    ("obs: an alert without a firing case", [(TESTS, "alertname: OutboxPoisonRows\n        exp_alerts:\n          - exp_labels: {severity: warning, instance: relay}", "alertname: OutboxPoisonRowsX\n        exp_alerts:\n          - exp_labels: {severity: warning, instance: relay}")], "OBS", "alert OutboxPoisonRows has no FIRING case"),
    ("obs: a firing entry with the wrong severity", [(TESTS, "alertname: OutboxPoisonRows\n        exp_alerts:\n          - exp_labels: {severity: warning, instance: relay}", "alertname: OutboxPoisonRows\n        exp_alerts:\n          - exp_labels: {severity: critical, instance: relay}")], "OBS", "a firing exp_alerts entry of OutboxPoisonRows"),
    ("obs: a firing entry with no exp_labels", [(TESTS, "alertname: OutboxPoisonRows\n        exp_alerts:\n          - exp_labels: {severity: warning, instance: relay}", "alertname: OutboxPoisonRows\n        exp_alerts:\n          - exp_annotations: {summary: x}")], "OBS", "a firing exp_alerts entry of OutboxPoisonRows"),
    ("obs: a firing entry with exp_labels null", [(TESTS, "alertname: OutboxPoisonRows\n        exp_alerts:\n          - exp_labels: {severity: warning, instance: relay}", "alertname: OutboxPoisonRows\n        exp_alerts:\n          - exp_labels: null")], "OBS", "a firing exp_alerts entry of OutboxPoisonRows"),
    ("obs: a firing entry with exp_labels ~", [(TESTS, "alertname: OutboxPoisonRows\n        exp_alerts:\n          - exp_labels: {severity: warning, instance: relay}", "alertname: OutboxPoisonRows\n        exp_alerts:\n          - exp_labels: ~")], "OBS", "a firing exp_alerts entry of OutboxPoisonRows"),
    ("obs: a firing entry for an alert with no rule", [(TESTS, "alertname: OutboxPoisonRows\n        exp_alerts:\n          - exp_labels: {severity: warning, instance: relay}", "alertname: OutboxPoisonRows\n        exp_alerts:\n          - exp_labels: {severity: warning, instance: relay}\n      - eval_time: 1m\n        alertname: GhostAlert\n        exp_alerts:\n          - exp_labels: {severity: warning, instance: relay}")], "OBS", "exp_alerts names an alert with no rule: GhostAlert"),
    ("obs: an expression uses an unlisted metric", [(RULES, "outbox_backlog_rows > 10000", "outbox_backlog_rowz > 10000")], "OBS", "outbox_backlog_rowz"),
    ("obs: a required metric nothing uses", [(REQ, "outbox_relay_up ", "outbox_unused_metric                       # nothing uses me\noutbox_relay_up ")], "OBS", "outbox_unused_metric is required but no outbox alert uses it"),
    ("obs: a severity that is not one", [(RULES, "          severity: warning\n        annotations:\n          summary: \"Outbox events are delivered late\"", "          severity: info\n        annotations:\n          summary: \"Outbox events are delivered late\"")], "OBS", "severity"),
]

HONEST = [
    ("columns of the table reordered", [(MIG1, "  key             text        NOT NULL CHECK (key <> '' AND octet_length(key) <= 512),\n  seq             bigint      NOT NULL CHECK (seq >= 0),\n", "  seq             bigint      NOT NULL CHECK (seq >= 0),\n  key             text        NOT NULL CHECK (key <> '' AND octet_length(key) <= 512),\n")]),
    ("keywords in lower case and a comment inside the table", [(MIG1, "  topic           text        NOT NULL CHECK (topic <> ''),\n", "  topic           text        not null check (topic <> ''), -- the destination\n")]),
    ("a storage option tuned within bounds", [(MIG1, "autovacuum_vacuum_scale_factor = 0.01", "autovacuum_vacuum_scale_factor = 0.02"), (MIG1, "autovacuum_vacuum_threshold = 1000", "autovacuum_vacuum_threshold = 2000")]),
    ("an index written with quoted, qualified names", [(MIG1, "CREATE INDEX outbox_published_idx ON outbox.outbox (published_at) WHERE published_at IS NOT NULL;", 'CREATE INDEX "outbox_published_idx" ON "outbox"."outbox" ("published_at") WHERE "published_at" IS NOT NULL;')]),
    ("a new migration adding an index and a nullable column", [("outbox/migrations/0004_outbox_topic_idx.sql", None, "CREATE INDEX outbox_topic_idx ON outbox.outbox (topic);\nALTER TABLE outbox.outbox ADD COLUMN IF NOT EXISTS note text;\n")]),
    ("the claim reformatted, lower-cased and commented", [(RELAY, "FOR UPDATE OF o SKIP LOCKED;", "for update of o\n  skip locked; /* the lock is the point */"), (RELAY, "ORDER BY o.txid, o.id\n", "order by o.txid,\n   o.id\n")]),
    ("a helper added to the relay", [(RELAY, "class SinkError(Exception):", "def helper():\n    return 1\n\n\nclass SinkError(Exception):")]),
    ("the example transaction on another business table, lower case", [(CLIENT, "UPDATE app.orders SET status = 'paid', version = version + 1 WHERE id = 42 RETURNING version;", "update app.invoices set state = 'paid', version = version + 1 where id = 42 returning version;")]),
    ("the acl check reformatted and commented", [(ACLC, "-- one read-only statement", "-- one read-only statement, reformatted\n")]),
    ("roles statements reordered and commented", [(ROLES, "GRANT USAGE, CREATE ON SCHEMA outbox TO app_migrator;\n", "-- the migrator builds the tables\nGRANT USAGE, CREATE ON SCHEMA outbox TO app_migrator;\n")]),
    ("an alert threshold and its text changed together", [(RULES, "outbox_oldest_unpublished_age_seconds > 60", "outbox_oldest_unpublished_age_seconds > 90")]),
    ("a new alert with its runbook section and both test cases", [
        (RULES, "      - alert: OutboxTableBloat", "      - alert: OutboxCycleErrors\n        expr: rate(outbox_relay_publish_failures_total[5m]) > 1\n        for: 5m\n        labels:\n          severity: warning\n        annotations:\n          summary: \"s\"\n          description: \"d\"\n          runbook: \"db/outbox/observability/RUNBOOK.md#outboxcycleerrors\"\n\n      - alert: OutboxTableBloat"),
        (RUNBOOK, "## OutboxTableBloat", "## OutboxCycleErrors\n\ntext\n\n## OutboxTableBloat"),
        (TESTS, "  # table bloat: 8000 dead of 10000 total", "  - interval: 1m\n    input_series:\n      - series: 'outbox_relay_publish_failures_total{instance=\"relay\"}'\n        values: '0+600x20'\n    alert_rule_test:\n      - {eval_time: 2m, alertname: OutboxCycleErrors, exp_alerts: []}\n      - eval_time: 12m\n        alertname: OutboxCycleErrors\n        exp_alerts:\n          - exp_labels: {severity: warning, instance: relay}\n            exp_annotations:\n              summary: \"s\"\n              description: \"d\"\n              runbook: \"db/outbox/observability/RUNBOOK.md#outboxcycleerrors\"\n\n  # table bloat: 8000 dead of 10000 total")]),
]


def judge(item, honest):
    name, edits = item[0], item[1]
    d, err = prepare(("h_" if honest else "m_") + re.sub(r"[^a-z0-9]+", "_", name.lower())[:60], edits)
    if err:
        return ("FAIL", name, err)
    rc, out = run_check(d)
    if honest:
        return ("ok", "honest variant stays green: " + name, "") if rc == 0 else ("FAIL", "honest variant stays green: " + name, "rc=%d %s" % (rc, out.strip().splitlines()[0:2]))
    rule, frag = item[2], item[3]
    line = [x for x in out.splitlines() if x.startswith("FAIL " + rule + " ") and frag in x]
    if rc == 1 and line:
        return ("ok", "RED %s: %s" % (rule, name), "")
    return ("FAIL", "RED %s: %s" % (rule, name), "rc=%d, wanted FAIL %s ... %r; got %s" % (rc, rule, frag, out.strip().splitlines()[:3]))


def section_mutations():
    rc, out = run_check(os.path.join(base, "db"))
    if rc == 0 and "0 findings" in out:
        say("ok", "control: the unmutated copy is green (%s)" % out.strip().splitlines()[-1])
    else:
        say("fail", "control: the unmutated copy is green", out.strip()[:300])
        return
    rc, out = run_check(DB)
    say("ok" if rc == 0 else "fail", "the check on the real tree is clean", out.strip().splitlines()[-1] if rc else "")
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as ex:
        res = list(ex.map(lambda it: judge(it, False), MUT)) + list(ex.map(lambda it: judge(it, True), HONEST))
    for kind, name, why in res:
        say("ok" if kind == "ok" else "fail", name, why)
    rules = {m[2] for m in MUT}
    want = {"MIG-FILES", "TABLE", "INDEX", "VACUUM", "GUARDS", "ROLES", "LEDGER", "RELAY-SQL", "RELAY-FLOW", "CLIENT", "COMPOSE", "CLAIMS", "OBS", "ACLCHECK"}
    say("ok" if rules == want else "fail", "every rule of the check has at least one mutation", "missing %s" % sorted(want - rules) if rules != want else "")


def section_relay_mutants():
    mp = os.path.join(DB, "outbox", "relay", "mutants.py")
    ln = subprocess.run([sys.executable, "-B", "-I", mp, "list"], capture_output=True, text=True).stdout.strip().splitlines()
    cells = [x.split("\t")[:2] for x in ln]
    files = {x.split("\t")[0]: x.split("\t")[2] for x in ln}
    live = subprocess.run([sys.executable, "-B", "-I", os.path.join(DB, "outbox", "relay", "live_test.py"), "--list"], capture_output=True, text=True).stdout.split()
    say("ok" if len(cells) == 22 else "fail", "mutants.py lists the twenty-two behaviour mutants", str(len(cells)))
    say("ok" if len(set(live)) == len(live) and live else "fail", "live_test.py lists its cases once each (%d)" % len(live))
    for name, cell in cells:
        say("ok" if cell in live else "fail", "mutant %s attacks a live case that exists" % name, cell)
    expect = {"mark-before-publish": ("RELAY-FLOW", "store.finish"), "no-skip-locked": ("RELAY-SQL", "SKIP LOCKED"),
              "cleanup-without-published-predicate": ("RELAY-SQL", "cleanup"), "order-by-id-without-horizon": ("RELAY-SQL", "pg_snapshot_xmin"),
              "no-head-of-line": ("RELAY-SQL", "o.head"), "cleanup-own-predicate-trigger-off": ("RELAY-SQL", "cleanup"), "claim-walks-the-whole-backlog": ("RELAY-SQL", "o.head"), "claim-walks-every-key": ("RELAY-SQL", "read the table directly"), "insert-guard-removed": ("GUARDS", "guard_insert"),
              "promote-without-key-lock": ("GUARDS", "FIRST"), "unique-head-index-removed": ("INDEX", "two heads"), "head-guard-rule-removed": ("GUARDS", "direct change"),
              "promote-without-key-lock-stress": ("GUARDS", "FIRST"), "lock-before-id-test": ("RELAY-SQL", "MATERIALIZED"),
              "lock-held-across-the-sink": ("RELAY-FLOW", "LOCK_SQL is used outside"), "lock-functions-left-public": ("GUARDS", "REVOKE EXECUTE ON FUNCTION outbox.lock_key"),
              "advisory-builtin-left-public": ("ROLES", "all 16 built-in advisory lock functions")}
    # behaviours only a live server can show: the static check cannot see them, so the mutant must APPLY (exactly once, the file changes) and the
    # static check must stay clean on the mutated copy (the claim is "caught live, not here", never an unchecked pass)
    live_only = {"no-busy-backoff", "headless-probe-without-timeout", "index-compare-accepts-any-index", "index-compare-whole-definition", "index-compare-ignores-relation"}
    for name, cell in cells:
        d = os.path.join(tmp, "rm_" + name)
        shutil.copytree(base, d)
        dst = os.path.join(d, "db", "outbox", files[name])
        r = subprocess.run([sys.executable, "-B", "-I", mp, "apply", name, os.path.join(base, "db", "outbox", files[name]), dst], capture_output=True, text=True)
        if r.returncode != 0:
            say("fail", "mutant %s applies exactly once" % name, r.stderr.strip()[:200])
            continue
        say("ok", "mutant %s applies exactly once and changes the file" % name)
        rc, out = run_check(os.path.join(d, "db"))
        if name in live_only:
            say("ok" if rc == 0 else "fail", "mutant %s is invisible to the static check and left to its live case %s" % (name, cell), out.strip()[:200] if rc else "")
            continue
        rule, frag = expect[name]
        hit = [x for x in out.splitlines() if x.startswith("FAIL " + rule) and frag in x]
        say("ok" if rc == 1 and hit else "fail", "mutant %s is RED under %s" % (name, rule), out.strip()[:200] if not hit else "")
    # the model test must also catch mark-before-publish (the loss vector), on the mutated copy
    d = os.path.join(tmp, "rm_mark-before-publish", "db", "outbox", "relay")
    p = subprocess.run([sys.executable, "-B", "-I", os.path.join(d, "test_relay_model.py")], capture_output=True, text=True)
    red = [x for x in p.stdout.splitlines() if x.startswith("FAIL ")]
    say("ok" if p.returncode == 1 and any("crash_between_publish_and_mark" in x or "crash_during_publish" in x or "publishes_each_row" in x for x in red) else "fail",
        "mutant mark-before-publish turns a model case RED (the loss vector)", "rc=%d %s" % (p.returncode, red[:2]))
    p = subprocess.run([sys.executable, "-B", "-I", os.path.join(base, "db", "outbox", "relay", "test_relay_model.py")], capture_output=True, text=True)
    say("ok" if p.returncode == 0 and re.search(r"\b15 passed, 0 failed", p.stdout) else "fail", "the model tests are green on the unmutated copy (control)", p.stdout.strip().splitlines()[-1] if p.stdout else p.stderr[:200])


def section_wrapper_lint():
    cases = (("an index on the existing table, not concurrently, no lock_timeout", "CREATE INDEX outbox_x_idx ON outbox.outbox (topic);\n", 1, "INDEX-NOT-CONCURRENTLY"),
             ("a non-transactional concurrent index with a lock_timeout", "-- migrate:no-transaction\nSET lock_timeout = '3s';\nCREATE INDEX CONCURRENTLY IF NOT EXISTS outbox_x_idx ON outbox.outbox (topic);\n", 0, "OK"),
             ("a concurrent index without a lock_timeout", "-- migrate:no-transaction\nCREATE INDEX CONCURRENTLY IF NOT EXISTS outbox_x_idx ON outbox.outbox (topic);\n", 1, "NO-LOCK-TIMEOUT"))
    for name, body, want_rc, frag in cases:
        d, err = prepare("w_" + re.sub(r"[^a-z]+", "_", name)[:30], [("outbox/migrations/0004_x_idx.sql", None, body)])
        p = subprocess.run(["bash", os.path.join(SCRIPTS, "db-outbox-check.sh"), "--db-dir", d], capture_output=True, text=True)
        out = p.stdout + p.stderr
        say("ok" if (p.returncode == want_rc and frag in out) else "fail", "wrapper (check + migration lint): %s -> rc %d" % (name, want_rc), "rc=%d %s" % (p.returncode, out.strip()[-160:]))


def section_sql_and_runner():
    t = S.tokenize("create table a (x text default 'it''s; fine'); -- c;\n/* /* ; */ ; */ select E'a\\'b;' ; $f$ x; y $f$ ;")
    st = S.split_statements(t)
    say("ok" if [s.words()[0] for s in st] == ["CREATE", "SELECT", "?dollar"] else "fail", "tokenizer: semicolons in strings, nested comments, E'' and dollar quotes do not split", str([s.words()[:1] for s in st]))
    for text, kind in (("CREATE TABLE t (a int);", "CREATE TABLE"), ("create unique index i on t (a);", "CREATE INDEX"), ("CREATE OR REPLACE FUNCTION f() RETURNS int LANGUAGE sql AS $$ SELECT 1 $$;", "CREATE FUNCTION"),
                       ("ALTER TABLE s.t ADD COLUMN b int;", "ALTER TABLE ADD COLUMN"), ("ALTER TABLE t ALTER COLUMN b SET DEFAULT 1;", "ALTER TABLE ALTER COLUMN SET DEFAULT"),
                       ("ALTER TABLE t SET (fillfactor = 70);", "ALTER TABLE SET ("), ("SET lock_timeout = '3s';", "SET timeout"), ("SET LOCAL statement_timeout TO '1min';", "SET timeout"),
                       ("CREATE TABLE t (a int[], b int DEFAULT 1::int);", "CREATE TABLE"), ("CREATE FUNCTION outbox.guard_insert() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $fn$ BEGIN RETURN NEW; END $fn$;", "CREATE FUNCTION"),
                       ("CREATE TABLE t (a int[], b int DEFAULT 1); CREATE VIEW v AS SELECT a[1:2] FROM t;", "CREATE TABLE"), ("REVOKE EXECUTE ON FUNCTION outbox.guard_insert() FROM PUBLIC;", "REVOKE EXECUTE (definer)"),
                       ("REVOKE EXECUTE ON FUNCTION outbox.lock_key(text) FROM PUBLIC;", "REVOKE EXECUTE (lock function)"), ("revoke all privileges on function outbox.try_lock_key ( TEXT ) from public;", "REVOKE EXECUTE (lock function)"),
                       ("GRANT EXECUTE ON FUNCTION outbox.lock_key(text) TO app_outbox_relay;", "GRANT EXECUTE (lock function)"),
                       ('GRANT EXECUTE ON FUNCTION outbox.lock_key(text) TO "app_outbox_relay";', "GRANT EXECUTE (lock function)"), ("GRANT EXECUTE ON FUNCTION outbox.lock_key(k text) TO app_outbox_relay;", "GRANT EXECUTE (lock function)"),
                       ("REVOKE EXECUTE ON FUNCTION outbox.try_lock_key(k text) FROM PUBLIC;", "REVOKE EXECUTE (lock function)"), ("grant execute on function outbox.try_lock_key(text) to app_outbox_relay;", "GRANT EXECUTE (lock function)"),
                       ("-- migrate:no-transaction\nCREATE UNIQUE INDEX CONCURRENTLY IF NOT EXISTS i ON app.t (a);", "CREATE INDEX CONCURRENTLY"), ("-- migrate:no-transaction\nSET statement_timeout TO '10min';\nCREATE INDEX CONCURRENTLY IF NOT EXISTS i ON outbox.t (a) WHERE note = 'CONCURRENTLY';", "CREATE INDEX CONCURRENTLY"),
                       ("-- migrate:no-transaction\nSET lock_timeout = '3s';\nCREATE INDEX CONCURRENTLY IF NOT EXISTS i ON app.t (a);", "CREATE INDEX CONCURRENTLY"), ("COMMENT ON TABLE t IS 'x';", "COMMENT"), ("CREATE TRIGGER x BEFORE INSERT ON t FOR EACH ROW EXECUTE FUNCTION f();", "CREATE TRIGGER")):
        ok, bad = S.parse_migration(text)
        say("ok" if not bad and kind in [k for k, _ in ok] else "fail", "classifier allows %s" % kind, str(bad))
    for text, frag in (("BEGIN;", "transaction control"), ("COMMIT;", "transaction control"), ("START TRANSACTION;", "transaction control"), ("SAVEPOINT a;", "transaction control"),
                       ("GRANT SELECT ON t TO x;", "GRANT"), ("REVOKE ALL ON t FROM x;", "REVOKE"), ("DROP TABLE t;", "DROP"), ("TRUNCATE t;", "TRUNCATE"),
                       ("DELETE FROM t;", "data changes"), ("INSERT INTO t VALUES (1);", "data changes"), ("UPDATE t SET a = 1;", "data changes"), ("COPY t FROM PROGRAM 'x';", "data changes"),
                       ("SET ROLE postgres;", "SET is allowed only"), ("DO $$ BEGIN END $$;", "not an allowed"), ("ALTER SYSTEM SET x = 1;", "not an allowed"), ("CREATE ROLE r;", "bootstrap work"),
                       ("CREATE DATABASE d;", "bootstrap work"), ("CREATE EXTENSION e;", "bootstrap work"), ("ALTER TABLE t DROP COLUMN a;", "not allowed"), ("ALTER TABLE t RENAME TO u;", "not allowed"),
                       ("CREATE INDEX CONCURRENTLY i ON t (a);", "CONCURRENTLY"), ("CREATE FUNCTION f() RETURNS int SECURITY DEFINER LANGUAGE sql AS $$ SELECT 1 $$;", "SECURITY DEFINER"),
                       ("SELECT 1;", "not an allowed"), ("SET search_path = x;", "SET is allowed only"), ("CREATE TABLE t (a text DEFAULT :'DBNAME');", "psql variable"), ("CREATE TABLE t (a text DEFAULT :x);", "psql variable"),
                       ('CREATE TABLE t (a text DEFAULT :"x");', "psql variable"), ("-- migrate:no-transaction\nCREATE TABLE t (a int);", "not CREATE [UNIQUE] INDEX CONCURRENTLY"),
                       ("-- migrate:no-transaction\nSET lock_timeout = '1s';", "exactly ONE"), ("-- migrate:no-transaction\nCREATE INDEX CONCURRENTLY IF NOT EXISTS i ON app.t (a);\nCREATE INDEX CONCURRENTLY IF NOT EXISTS j ON app.t (b);", "exactly ONE"),
                       ("SELECT 1;\n-- migrate:no-transaction\nCREATE INDEX CONCURRENTLY i ON s.t (a);", "not an allowed"),
                       # the probes of the SECURITY DEFINER / no-transaction review: each was ACCEPTED by the first version of the classifier
                       ("CREATE FUNCTION outbox.f(a text DEFAULT 'set search_path = pg_catalog') RETURNS int LANGUAGE sql SECURITY DEFINER AS $$ SELECT 1 $$;", "SECURITY DEFINER is allowed only"),
                       ("CREATE FUNCTION outbox.guard_insert() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$ BEGIN RETURN NEW; END $$;", "exactly one `SET search_path"),
                       ("CREATE FUNCTION outbox.guard_insert() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER -- SET search_path = pg_catalog, pg_temp\nAS $$ BEGIN RETURN NEW; END $$;", "exactly one `SET search_path"),
                       ("CREATE FUNCTION outbox.other() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$ BEGIN RETURN NEW; END $$;", "SECURITY DEFINER is allowed only"),
                       ("CREATE FUNCTION outbox.guard_insert() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS 'BEGIN RETURN NEW; END';", "dollar-quoted"),
                       ("CREATE FUNCTION outbox.zz() RETURNS int LANGUAGE sql SECURITY /* x */ DEFINER SET search_path = pg_catalog, pg_temp AS $$ SELECT 1 $$;", "SECURITY DEFINER is allowed only"),
                       ("CREATE FUNCTION outbox.guard_insert() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path FROM CURRENT AS $$ BEGIN RETURN NEW; END $$;", "exactly one `SET search_path"),
                       ("CREATE FUNCTION outbox.guard_insert() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO pg_catalog, pg_temp AS $$ BEGIN RETURN NEW; END $$;", "exactly one `SET search_path"),
                       ("REVOKE EXECUTE ON FUNCTION outbox.other() FROM PUBLIC;", "only `REVOKE EXECUTE"),
                       # the function privilege statements: exactly the allowlisted shapes and nothing broader (each of these is a plausible widening)
                       ("GRANT EXECUTE ON FUNCTION outbox.lock_key(text) TO app_rw;", "only `REVOKE EXECUTE"),
                       ("GRANT EXECUTE ON FUNCTION outbox.lock_key(text) TO PUBLIC;", "only `REVOKE EXECUTE"),
                       ("GRANT EXECUTE ON FUNCTION outbox.lock_key(text) TO app_outbox_relay2;", "only `REVOKE EXECUTE"),
                       ('GRANT EXECUTE ON FUNCTION outbox.lock_key(text) TO "APP_OUTBOX_RELAY";', "only `REVOKE EXECUTE"),
                       ('GRANT EXECUTE ON FUNCTION outbox.lock_key(text) TO "app_rw";', "only `REVOKE EXECUTE"),
                       ('GRANT EXECUTE ON FUNCTION outbox.lock_key(text) TO "app_outbox_relay", app_rw;', "only `REVOKE EXECUTE"),
                       ("GRANT EXECUTE ON FUNCTION outbox.lock_key(k int) TO app_outbox_relay;", "only `REVOKE EXECUTE"),
                       ("GRANT EXECUTE ON FUNCTION outbox.lock_key(k text, j text) TO app_outbox_relay;", "only `REVOKE EXECUTE"),
                       ("GRANT EXECUTE ON FUNCTION outbox.lock_key(text) TO app_outbox_relay, app_rw;", "only `REVOKE EXECUTE"),
                       ("GRANT EXECUTE ON FUNCTION outbox.lock_key(text) TO app_rw -- app_outbox_relay\n;", "only `REVOKE EXECUTE"),
                       ("GRANT EXECUTE ON FUNCTION outbox.lock_key(text) TO app_outbox_relay WITH GRANT OPTION;", "only `REVOKE EXECUTE"),
                       ("GRANT ALL ON FUNCTION outbox.lock_key(text) TO app_outbox_relay;", "only `REVOKE EXECUTE"),
                       ("GRANT EXECUTE ON FUNCTION outbox.guard_insert() TO app_outbox_relay;", "only `REVOKE EXECUTE"),
                       ("GRANT EXECUTE ON FUNCTION outbox.other(text) TO app_outbox_relay;", "only `REVOKE EXECUTE"),
                       ("GRANT EXECUTE ON FUNCTION outbox.lock_key(int) TO app_outbox_relay;", "only `REVOKE EXECUTE"),
                       ("GRANT EXECUTE ON FUNCTION outbox.lock_key(text, text) TO app_outbox_relay;", "only `REVOKE EXECUTE"),
                       ("GRANT EXECUTE ON FUNCTION outbox.lock_key() TO app_outbox_relay;", "only `REVOKE EXECUTE"),
                       ('GRANT EXECUTE ON FUNCTION "outbox"."lock_key"(text) TO app_outbox_relay;', "only `REVOKE EXECUTE"),
                       ("GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA outbox TO app_outbox_relay;", "only `REVOKE EXECUTE"),
                       ("GRANT EXECUTE ON FUNCTION outbox.lock_key(text) TO app_outbox_relay GRANTED BY app_owner;", "only `REVOKE EXECUTE"),
                       ("GRANT USAGE ON SCHEMA outbox TO app_outbox_relay;", "only `REVOKE EXECUTE"),
                       ("REVOKE EXECUTE ON FUNCTION outbox.lock_key(text) FROM PUBLIC CASCADE;", "only `REVOKE EXECUTE"),
                       ("REVOKE EXECUTE ON FUNCTION outbox.lock_key(text) FROM app_outbox_relay;", "only `REVOKE EXECUTE"),
                       ("REVOKE EXECUTE ON FUNCTION outbox.lock_key(text) FROM PUBLIC, app_rw;", "only `REVOKE EXECUTE"),
                       ("REVOKE EXECUTE ON FUNCTION outbox.lock_key(text, text) FROM PUBLIC;", "only `REVOKE EXECUTE"),
                       ("REVOKE GRANT OPTION FOR EXECUTE ON FUNCTION outbox.lock_key(text) FROM PUBLIC;", "only `REVOKE EXECUTE"),
                       ("REVOKE EXECUTE ON FUNCTION outbox.guard_insert(text) FROM PUBLIC;", "only `REVOKE EXECUTE"),
                       ("CREATE FUNCTION outbox.guard_insert(i integer) RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$ BEGIN RETURN NULL; END $$;", "no arguments"),
                       ("-- migrate:no-transaction\nCREATE TABLE index_concurrently (a int);\nCREATE INDEX CONCURRENTLY IF NOT EXISTS i ON app.t (a);", "not CREATE [UNIQUE] INDEX CONCURRENTLY"),
                       ("-- migrate:no-transaction\nCREATE INDEX x ON app.t (a) WHERE note = 'CONCURRENTLY';", "not CREATE [UNIQUE] INDEX CONCURRENTLY"),
                       ("-- migrate:no-transaction\nCREATE INDEX CONCURRENTLY IF NOT EXISTS x ON other_schema.t (a);", "only app, outbox"),
                       ("-- migrate:no-transaction\nDROP INDEX CONCURRENTLY x;", "no-transaction file holds only"),
                       ("-- migrate:no-transaction\nCREATE INDEX CONCURRENTLY IF NOT EXISTS ON outbox.outbox (topic);", "unquoted index NAME"),
                       ("-- migrate:no-transaction\nCREATE INDEX CONCURRENTLY i ON app.t (a);", "IF NOT EXISTS"),
                       ("-- migrate:no-transaction\nSET role postgres;\nCREATE INDEX CONCURRENTLY IF NOT EXISTS i ON app.t (a);", "SET is allowed only"),
                       ("-- migrate:no-transaction\nSET session_authorization postgres;\nCREATE INDEX CONCURRENTLY IF NOT EXISTS i ON app.t (a);", "SET is allowed only"),
                       ("-- migrate:no-transaction\nSET lock_timeout = '3s; DROP TABLE x';\nCREATE INDEX CONCURRENTLY IF NOT EXISTS i ON app.t (a);", "must be a duration"),
                       ("-- migrate:no-transaction\nSET idle_in_transaction_session_timeout = '1s';\nCREATE INDEX CONCURRENTLY IF NOT EXISTS i ON app.t (a);", "only lock_timeout and statement_timeout"),
                       ('-- migrate:no-transaction\nCREATE INDEX CONCURRENTLY IF NOT EXISTS "MyIdx" ON app.t (a);', "unquoted index NAME"), ("VACUUM t;", "not an allowed"), ("\"BEGIN\";", "unrecognised"), ("CREATE TABLE t (a int)", "terminating"), ("CREATE TABLE t (a int); \\! x", "meta-command"),
                       ("", "no statement")):
        ok, bad = S.parse_migration(text)
        say("ok" if bad and frag in bad[0][1] else "fail", "classifier refuses %r (%s)" % (text[:36], frag), str(bad))
    sys.path.insert(0, os.path.join(DB, "py"))
    import migrate as M  # noqa: E402
    d = os.path.join(tmp, "mig")
    for name, files, frag in (("a gap", {"0001_a.sql": "CREATE TABLE t (a int);", "0003_c.sql": "CREATE TABLE u (a int);"}, "gap: expected version 2"),
                              ("a duplicate", {"0001_a.sql": "CREATE TABLE t (a int);", "0001_b.sql": "CREATE TABLE u (a int);"}, "duplicate"),
                              ("a bad name", {"1_a.sql": "CREATE TABLE t (a int);"}, "not NNNN_snake_case.sql"),
                              ("an upper-case name", {"0001_A.sql": "CREATE TABLE t (a int);"}, "not NNNN_snake_case.sql"),
                              ("starting at 0002", {"0002_a.sql": "CREATE TABLE t (a int);"}, "gap: expected version 1"),
                              ("a refused statement", {"0001_a.sql": "CREATE TABLE t (a int);\nGRANT ALL ON t TO x;"}, "statements: 0001_a.sql:2: GRANT"),
                              ("an empty directory", {}, "no migration files")):
        shutil.rmtree(d, ignore_errors=True)
        os.makedirs(d)
        for f, b in files.items():
            with open(os.path.join(d, f), "w") as fh:
                fh.write(b)
        try:
            M.load_files(d)
            say("fail", "runner refuses %s before connecting" % name, "accepted")
        except M.Refuse as e:
            say("ok" if frag in str(e) else "fail", "runner refuses %s before connecting" % name, str(e))
    shutil.rmtree(d, ignore_errors=True)
    os.makedirs(d)
    with open(os.path.join(d, "0001_a.sql"), "w") as fh:
        fh.write("CREATE TABLE t (a int);\n")
    f = M.load_files(d)
    import hashlib
    say("ok" if f[0][0] == 1 and f[0][2] == hashlib.sha256(b"CREATE TABLE t (a int);\n").hexdigest() else "fail", "runner reads a good directory and checksums the file bytes")
    real = M.load_files(os.path.join(DB, "outbox", "migrations"))
    say("ok" if [x[1] for x in real] == ["0001_outbox.sql", "0002_outbox_guards.sql", "0003_outbox_lock_acl.sql"] else "fail", "the real migrations load through the runner's own reader", str([x[1] for x in real]))
    for argv, rc, frag in (([], 2, ""), (["--stream", "Bad", "--dir", d, "--psql-argv-json", "[\"psql\"]"], 2, "stream"),
                           (["--stream", "x", "--dir", d, "--psql-argv-json", "not json"], 2, "JSON"),
                           (["--stream", "x", "--dir", os.path.join(tmp, "nope"), "--psql-argv-json", "[\"true\"]"], 1, "REFUSE: dir")):
        p = subprocess.run([sys.executable, "-B", "-I", os.path.join(DB, "py", "migrate.py"), *argv], capture_output=True, text=True)
        say("ok" if p.returncode == rc and frag in p.stderr else "fail", "migrate.py exits %d for %s" % (rc, argv[:1] or "no arguments"), "rc=%d %s" % (p.returncode, p.stderr.strip()[:120]))


FAKE = r'''
import os, sys, time
mode = os.environ.get("FAKE_MODE", "ok")
n = 0
for l in sys.stdin:
    l = l.rstrip("\n")
    if l.startswith("\\echo "):
        n += 1
        if mode == "late-error" and n == 2:
            print(l[6:], flush=True)          # the answer first,
            time.sleep(0.2)
            print("ERROR:  division by zero", flush=True)   # the error AFTER the sentinel: an unordered stream
        elif mode == "hang" and n >= 2:
            time.sleep(30)
        else:
            print(l[6:], flush=True)
    elif "1/0" in l and mode != "late-error":
        print("ERROR:  division by zero", flush=True)
    elif l.startswith("SELECT 7"):
        print("7", flush=True)
'''


def section_session():
    import pgsession as G
    fake = os.path.join(tmp, "fakepsql.py")
    with open(fake, "w") as f:
        f.write(FAKE)
    env0 = dict(os.environ)
    try:
        os.environ["FAKE_MODE"] = "ok"
        s = G.Session([sys.executable, "-B", "-I", fake], timeout=5)
        r = s.query("SELECT 7")
        say("ok" if r == ["7"] else "fail", "session: rows come back, the sentinel is consumed", str(r))
        try:
            s.query("SELECT 1/0")
            say("fail", "session: a server error raises", "no error")
        except G.PsqlError as e:
            say("ok" if "division by zero" in str(e) and not e.gone else "fail", "session: a server error raises PsqlError and the session stays usable", str(e))
        say("ok" if s.query("SELECT 7") == ["7"] else "fail", "session: usable after an error")
        s.close()
        os.environ["FAKE_MODE"] = "late-error"
        try:
            G.Session([sys.executable, "-B", "-I", fake], timeout=5)
            say("fail", "session: an error arriving after the sentinel is refused at start", "accepted")
        except G.PsqlError as e:
            say("ok" if "does not deliver errors in order" in str(e) else "fail", "session: an error arriving after the sentinel is refused at start", str(e))
        os.environ["FAKE_MODE"] = "hang"
        try:
            G.Session([sys.executable, "-B", "-I", fake], timeout=1.0)
            say("fail", "session: a psql that stops answering times out", "accepted")
        except G.PsqlError as e:
            say("ok" if e.gone and "timeout" in str(e) else "fail", "session: a psql that stops answering times out and the session is gone", str(e))
        try:
            G.Session(["/nonexistent/psql"], timeout=2)
            say("fail", "session: a missing client is an error", "accepted")
        except (G.PsqlError, OSError) as e:
            say("ok", "session: a missing client is an error (%s)" % type(e).__name__)
    finally:
        os.environ.clear()
        os.environ.update(env0)
    say("ok" if G.lit("a'b") == "'a''b'" else "fail", "session: lit() doubles quotes")
    try:
        G.lit("a\x00b")
        say("fail", "session: lit() refuses NUL", "accepted")
    except ValueError:
        say("ok", "session: lit() refuses NUL")


def section_model_and_promtool():
    p = subprocess.run([sys.executable, "-B", "-I", os.path.join(DB, "outbox", "relay", "test_relay_model.py")], capture_output=True, text=True)
    last = p.stdout.strip().splitlines()[-1] if p.stdout.strip() else p.stderr[:200]
    say("ok" if p.returncode == 0 and "15 passed, 0 failed" in last else "fail", "relay model tests: %s" % last)
    pt = shutil.which("promtool")
    if not pt:
        say("skip", "promtool test rules on the outbox alerts", "no promtool on PATH; scripts/db-outbox-live.sh runs it in the pinned image")
        return
    ad = os.path.join(DB, "observability", "alerts")
    for cmd in (["check", "rules", os.path.join(ad, "outbox.rules.yml")], ["test", "rules", os.path.join(ad, "outbox.rules.test.yml")]):
        r = subprocess.run([pt] + cmd, capture_output=True, text=True)
        say("ok" if r.returncode == 0 else "fail", "promtool %s" % " ".join(cmd[:2]), (r.stdout + r.stderr)[-200:])


try:
    section_mutations()
    section_relay_mutants()
    section_wrapper_lint()
    section_sql_and_runner()
    section_session()
    section_model_and_promtool()
finally:
    shutil.rmtree(tmp, ignore_errors=True)
print("\n".join(LINES))
print("%d ok, %d failed%s" % (OK, BAD, (", %d skipped" % SKIP) if SKIP else ""))
sys.exit(1 if BAD else 0)
