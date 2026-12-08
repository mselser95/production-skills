#!/usr/bin/env python3
"""migrate.py - forward-only migration runner for PostgreSQL, with a ledger.

  python3 -I -B migrate.py --stream NAME --dir DIR --psql-argv-json '["psql", ...]' [--lock-wait SECONDS]

Applies DIR/NNNN_name.sql in order to the database the argv connects to, as the role the argv names (the
module's app_migrator). One SESSION runs the whole thing; the psql argv is the caller's (the live script
starts it with `docker exec -i ... psql`; a service starts a plain psql with its own connection settings).

What a file may be: any number of statements of the kinds sqlclass.classify allows (CREATE TABLE/INDEX/
FUNCTION/TRIGGER/VIEW/SEQUENCE/TYPE, ALTER TABLE add column/constraint/set default/set storage options,
COMMENT). No transaction control, GRANT/REVOKE, DROP, data changes, SET, DO, CREATE ... CONCURRENTLY or
SECURITY DEFINER: the runner refuses the file before it connects (the same classifier the static check uses).

A file whose FIRST LINE is `-- migrate:no-transaction` runs OUTSIDE a transaction: it may hold `SET <timeout>` lines and exactly
one `CREATE [UNIQUE] INDEX CONCURRENTLY` on a schema-qualified table (what the module's migration lint demands for an index on an
existing table). It is recorded in the ledger only AFTER it succeeded and the index is valid. A run that dies mid-build leaves an INVALID
index: the next run finds it (pg_index.indisvalid), drops it with DROP INDEX CONCURRENTLY and rebuilds; a valid index that exists
(the run died after the build, before the ledger row) is recorded without a second build. The file must say
`IF NOT EXISTS` and name the index, schema-qualified table in app or outbox, unquoted names (sqlclass.parse_concurrent_index). SET lines in any file may set only the lock,
statement and idle-in-transaction timeouts; the runner resets those three after each file and never before it.

Transactions: DDL is transactional on this engine, so each migration runs as ONE transaction that also
records the migration in the ledger (app_meta.schema_migrations, via record_migration()). A migration that
fails leaves NOTHING: no partial objects, no ledger row, no "dirty" state to repair. The failed file is named
and the run stops; the earlier files stay applied.

Refuses (exit 1, nothing applied by that run): a file not named NNNN_snake_case.sql, a duplicate number, a gap
(the first must be 0001), a file the classifier refuses, an applied version whose file is missing or whose
bytes changed (sha256 in the ledger), a ledger the migrator cannot read. Lock: one advisory lock for the whole
run; a second migrator waits --lock-wait seconds (default 60) and then exits 75 with the holder named as
"another migration is running"; it never runs two at once. Exit 2: usage. Exit 3: the database was unreachable.
"""
import argparse
import hashlib
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pgsession  # noqa: E402
import sqlclass  # noqa: E402

NAME = re.compile(r"^([0-9]{4})_[a-z0-9_]+\.sql$")
LOCK_KEY = "hashtext('app_meta.schema_migrations')"
STREAM = re.compile(r"^[a-z][a-z0-9_]{0,31}$")


class Refuse(Exception):
    pass


def load_files(d):
    """-> [(version, filename, sha256, [(kind, Statement)], raw_text)], all validated. Raises Refuse."""
    try:
        names = sorted(os.listdir(d))
    except OSError as e:
        raise Refuse("dir: cannot read %s (%s)" % (d, e.strerror))
    out, seen = [], set()
    for b in names:
        if b.startswith(".") or os.path.isdir(os.path.join(d, b)):
            continue
        m = NAME.match(b)
        if not m:
            if b.endswith(".md"):
                continue
            raise Refuse("name: %s is not NNNN_snake_case.sql" % b)
        v = int(m.group(1))
        if v in seen:
            raise Refuse("duplicate: version %d appears twice" % v)
        seen.add(v)
        if v != len(out) + 1:
            raise Refuse("gap: expected version %d, found %d (%s)" % (len(out) + 1, v, b))
        with open(os.path.join(d, b), "rb") as fh:
            raw = fh.read()
        text = raw.decode("utf-8", "strict")
        ok, bad = sqlclass.parse_migration(text)
        if bad:
            raise Refuse("statements: %s:%d: %s" % (b, bad[0][0], bad[0][1]))
        if sqlclass.migration_mode(text) == "no-transaction":
            tgt, why = sqlclass.concurrent_index_target(ok)
            if tgt is None:
                raise Refuse("statements: %s: %s" % (b, why))
        out.append((v, b, hashlib.sha256(raw).hexdigest(), ok, text))
    if not out:
        raise Refuse("gap: no migration files in %s" % d)
    return out


RESET_TIMEOUTS = "RESET lock_timeout; RESET statement_timeout; RESET idle_in_transaction_session_timeout;"


def index_state(s, schema, name):
    """'valid' | 'invalid' | None for the index schema.name"""
    rows = s.query("SELECT CASE WHEN i.indisvalid AND i.indisready THEN 'valid' ELSE 'invalid' END FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid "
                   "JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = %s AND c.relname = %s;" % (pgsession.lit(schema.lower()), pgsession.lit(name.lower())))
    rows = [x for x in rows if x in ("valid", "invalid")]
    return rows[0] if rows else None


def _tok_sql(tokens):
    """the SQL text of a token run (statement tails only): a space between tokens except between two punctuation marks, so `:` `:` stays `::`
    and `<` `=` stays `<=`; a quoted identifier is quoted again. The token reader keeps the delimiters of strings and dollar quotes."""
    out, prev = [], None
    for kind, text, _ in tokens:
        x = '"%s"' % text.replace('"', '""') if kind == "qident" else text
        if out and not (kind == "punct" and prev == "punct"):
            out.append(" ")
        out.append(x)
        prev = kind
    return "".join(out)


def index_matches(s, schema, name, stmt):
    """Does the existing VALID index schema.name equal what the file's statement would create? The SERVER decides: the file's statement is run
    (not concurrently, no IF NOT EXISTS) against an empty scratch copy of the table (a table of its own name, created and dropped by one rolled-back
    transaction: the migrator may create tables in the schema but holds no TEMP privilege), and the two definitions are compared as PostgreSQL prints them (pg_get_indexdef from `USING` on: access method, key columns with
    operator class, collation, ordering and NULLS, INCLUDE, storage parameters, predicate, uniqueness is the prefix). Spelling the server
    normalises (an implicit `USING btree`, default operator classes, quoting, case, the cast and parentheses of a predicate) therefore compares
    equal and every real difference does not. -> None when they match, else a sentence naming both definitions. If the probe cannot run, the answer
    is a refusal that says why (never a guess)."""
    t = stmt.toks
    uniq = t[1][1].upper() == "UNIQUE"
    i = [k for k, x in enumerate(t) if x[0] == "word" and x[1].upper() == "ON"][0] + 1
    if t[i][1].upper() == "ONLY":
        i += 1
    tschema, tname = t[i][1].lower(), t[i + 2][1].lower()
    rest = _tok_sql(t[i + 3:])
    q = lambda x: '"%s"' % x.replace('"', '""')  # noqa: E731
    # the scratch table is named from this session's backend pid: unique per session, a neutral module prefix, and a clash with a user table is a loud failure
    # of the CREATE TABLE below (reported as a failed probe), never a silent reuse. Every name is substituted from the parsed parts, never over SQL text.
    try:
        pid = int([x for x in s.query("SELECT pg_backend_pid();") if x.strip().isdigit()][0])
    except (IndexError, ValueError, pgsession.PsqlError) as e:
        return "the existing index could not be compared with the file's (no backend pid: %s)" % str(e)[:120]
    probe_t, probe_i = "migrate_probe_%d" % pid, "migrate_probe_%d_ix" % pid
    scratch = "%s.%s" % (q(tschema), q(probe_t))
    probe = ("BEGIN;\nCREATE TABLE %s (LIKE %s.%s INCLUDING DEFAULTS INCLUDING GENERATED);\nCREATE %sINDEX %s ON %s %s;\n"
             "SELECT json_build_object('want', pg_get_indexdef('%s.%s'::regclass), 'have', pg_get_indexdef(%s::regclass),\n"
             " 'have_schema', (SELECT n.nspname FROM pg_index i JOIN pg_class c ON c.oid = i.indrelid JOIN pg_namespace n ON n.oid = c.relnamespace WHERE i.indexrelid = %s::regclass),\n"
             " 'have_table', (SELECT c.relname FROM pg_index i JOIN pg_class c ON c.oid = i.indrelid WHERE i.indexrelid = %s::regclass))::text;\nROLLBACK;"
             % (scratch, q(tschema), q(tname), "UNIQUE " if uniq else "", q(probe_i), scratch, rest, q(tschema), q(probe_i),
                pgsession.lit("%s.%s" % (q(schema.lower()), q(name.lower()))), pgsession.lit("%s.%s" % (q(schema.lower()), q(name.lower()))), pgsession.lit("%s.%s" % (q(schema.lower()), q(name.lower())))))
    try:
        rows = s.query(probe)
    except pgsession.PsqlError as e:
        try:
            s.query("ROLLBACK;")
        except pgsession.PsqlError:
            pass
        return "the existing index could not be compared with the file's (the probe on an empty scratch copy of %s.%s failed: %s)" % (tschema, tname, str(e)[:200])
    row = json.loads([x for x in rows if x.startswith("{")][0])
    # the indexed RELATION is compared explicitly: the definition tail below starts at USING, after the table, so an index of the same name on another
    # table (same schema: an index lives in its table's schema) with the same columns would otherwise be taken for this one
    if (row["have_schema"], row["have_table"]) != (tschema, tname):
        return "the existing index is on %s.%s, the file's table is %s.%s" % (row["have_schema"], row["have_table"], tschema, tname)
    tail = lambda d: d[d.index(" USING "):] if " USING " in d else d  # noqa: E731
    pre = lambda d: d.split(" INDEX ")[0]  # noqa: E731
    if pre(row["want"]) != pre(row["have"]) or tail(row["want"]) != tail(row["have"]):
        return "the definitions differ (pg_get_indexdef). The file creates: %s INDEX %s ON %s.%s%s. The existing index is: %s" % (pre(row["want"]), name, tschema, tname, tail(row["want"]), row["have"])
    return None


def run_no_tx(s, stream, v, b, sha, ok_stmts, text):
    (schema, name), _ = sqlclass.concurrent_index_target(ok_stmts)
    st = index_state(s, schema, name)
    if st == "invalid":
        print("migrate: %s.%s is INVALID (an earlier build was interrupted): dropping it to rebuild" % (schema, name))
        s.query('DROP INDEX CONCURRENTLY IF EXISTS "%s"."%s";' % (schema.replace('"', '""'), name.replace('"', '""')))
    if st == "valid":
        # the run died after a successful build and before the ledger row: do not build again, only record
        why = index_matches(s, schema, name, [st for k, st in ok_stmts if k == "CREATE INDEX CONCURRENTLY"][0])
        if why:
            raise Refuse("failed: %s: an index named %s.%s exists and is valid but is NOT the one this file creates (%s); nothing was recorded. To go on: inspect it with "
                         "`SELECT pg_get_indexdef('%s.%s'::regclass)`, then either drop it (`DROP INDEX CONCURRENTLY %s.%s;`, as its owner) and run again, or give the "
                         "file's index another name" % (b, schema, name, why, schema, name, schema, name))
        print("migrate: %s.%s already exists, is valid and matches the file (an earlier run died before recording it): recording %s" % (schema, name, b))
    else:
        s.query(text)
        s.query(RESET_TIMEOUTS)
    if index_state(s, schema, name) != "valid":
        raise Refuse("failed: %s: the index %s.%s is not valid after the build; nothing was recorded" % (b, schema, name))
    s.query("SELECT app_meta.record_migration(%s, %d, %s, %s);" % (pgsession.lit(stream), v, pgsession.lit(b[:-4]), pgsession.lit(sha)))


def main(argv):
    ap = argparse.ArgumentParser(prog="migrate.py")
    ap.add_argument("--stream", required=True)
    ap.add_argument("--dir", required=True)
    ap.add_argument("--psql-argv-json", required=True)
    ap.add_argument("--lock-wait", type=int, default=60)
    a = ap.parse_args(argv)
    if not STREAM.match(a.stream):
        print("usage: --stream must match [a-z][a-z0-9_]{0,31}", file=sys.stderr)
        return 2
    try:
        psql_argv = json.loads(a.psql_argv_json)
        assert isinstance(psql_argv, list) and psql_argv and all(isinstance(x, str) for x in psql_argv)
    except (ValueError, AssertionError):
        print("usage: --psql-argv-json must be a JSON list of strings", file=sys.stderr)
        return 2
    try:
        files = load_files(a.dir)
    except Refuse as e:
        print("REFUSE: %s" % e, file=sys.stderr)
        return 1
    except UnicodeDecodeError as e:
        print("REFUSE: encoding: a migration is not UTF-8 (%s)" % e, file=sys.stderr)
        return 1
    try:
        s = pgsession.Session(psql_argv, timeout=a.lock_wait + 30)
    except pgsession.PsqlError as e:
        print("migrate: database unreachable: %s" % e, file=sys.stderr)
        return 3
    try:
        try:
            s.query("SET lock_timeout = '%ds';" % a.lock_wait)
            s.query("SELECT pg_advisory_lock(%s);" % LOCK_KEY)
        except pgsession.PsqlError as e:
            if "lock timeout" in str(e):
                print("REFUSE: lock: another migration is running (waited %ds)" % a.lock_wait, file=sys.stderr)
                return 75
            raise
        s.query("RESET lock_timeout;")   # only undoes the lock wait set above, BEFORE any migration runs; a migration's own SET is never reset before it is used
        try:
            rows = s.query("SELECT json_build_object('version', version, 'name', name, 'checksum', checksum)::text "
                           "FROM app_meta.schema_migrations WHERE stream = %s ORDER BY version;" % pgsession.lit(a.stream))
        except pgsession.PsqlError as e:
            print("REFUSE: ledger: app_meta.schema_migrations is not readable (%s); the overlay bootstrap (outbox/bootstrap/15-ledger.sql) creates it" % e, file=sys.stderr)
            return 1
        have = {}
        for ln in rows:
            if ln.startswith("{"):
                r = json.loads(ln)
                have[r["version"]] = r
        for v in sorted(have):
            if v > len(files):
                print("REFUSE: missing file: version %d is applied but has no file" % v, file=sys.stderr)
                return 1
            f = files[v - 1]
            if f[2] != have[v]["checksum"] or f[1][:-4] != have[v]["name"]:
                print("REFUSE: checksum: %s changed after it was applied (a migration is never edited; add a new one)" % f[1], file=sys.stderr)
                return 1
        if sorted(have) != list(range(1, len(have) + 1)):
            print("REFUSE: out of order: the ledger holds versions %s" % sorted(have), file=sys.stderr)
            return 1
        applied = 0
        for v, b, sha, ok_stmts, text in files:
            if v in have:
                continue
            if sqlclass.migration_mode(text) == "no-transaction":
                try:
                    run_no_tx(s, a.stream, v, b, sha, ok_stmts, text)
                except pgsession.PsqlError as e:
                    print("REFUSE: failed: %s stopped with an error (the ledger has no row for it; an invalid index it left is dropped by the next run): %s" % (b, e), file=sys.stderr)
                    return 1
                except Refuse as e:
                    print("REFUSE: %s" % e, file=sys.stderr)
                    return 1
                print("applied %s" % b)
                applied += 1
                continue
            block = "BEGIN;\n%s\nSELECT app_meta.record_migration(%s, %d, %s, %s);\nCOMMIT;" % (
                text, pgsession.lit(a.stream), v, pgsession.lit(b[:-4]), pgsession.lit(sha))
            try:
                s.query(block)
            except pgsession.PsqlError as e:
                if not e.gone:
                    try:
                        s.query("ROLLBACK;")
                    except pgsession.PsqlError:
                        pass
                print("REFUSE: failed: %s stopped with an error and was rolled back, nothing of it remains: %s" % (b, e), file=sys.stderr)
                return 1
            s.query(RESET_TIMEOUTS)
            print("applied %s" % b)
            applied += 1
        print("migrate: %d applied, %d total (stream %s)" % (applied, len(files), a.stream))
        return 0
    finally:
        s.close()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
