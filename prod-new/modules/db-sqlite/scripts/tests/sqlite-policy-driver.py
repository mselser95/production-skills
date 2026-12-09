#!/usr/bin/env python3
"""sqlite-policy-driver.py TREE: the detector-level rows for the migration policy (standard library only).

TREE is a unit-shaped directory (TREE/sqlite/bootstrap/migrate.py, migrate_policy.py, migrations/, pragmas.sql). The driver loads THAT tree's
runner, evaluates every row below against it and prints one line per row: `ROW<TAB>OK` when the verdict is the expected one, else
`ROW<TAB>DIFF <what it was>`. It is run by sqlite-behaviour-test.py (group `policy`) on the real tree (every row must be OK) and on mutated
copies (the row a mutation targets must turn DIFF). A row whose input the engine would execute is run against the real engine on an
in-memory or scratch database: the claims about SQLite are proven by running it, never asserted."""
import importlib.util, os, sqlite3, subprocess, sys, tempfile

sys.dont_write_bytecode = True
TREE = os.path.abspath(sys.argv[1]); B = TREE + "/sqlite/bootstrap"
KILL = sys.argv[3] if len(sys.argv) > 3 else ""      # the row a mutant is judged on: the only HEAVY row (one that fills the disk when the bound is gone) it may run
HEAVY = {"r-reviewer-insert-cte-ends-in-budget"}
FAMILY = sys.argv[2] if len(sys.argv) > 2 else ""      # only the rows whose name starts `FAMILY-` (a mutant is judged on its own family)
sp = importlib.util.spec_from_file_location("migrate_under_test", B + "/migrate.py"); migrate = importlib.util.module_from_spec(sp); sp.loader.exec_module(migrate)
P = migrate.P
TMP = tempfile.mkdtemp(prefix="policy-driver.")
ROWS = []
T1 = "CREATE TABLE a(x INTEGER) STRICT;\n"


def row(name, expect):
    def deco(fn): ROWS.append((name, expect, fn)); return fn
    return deco


def first(probs): return probs[0] if probs else "clean"


def static(name, raw, expect):
    """validate_bytes(raw): the first problem must contain `expect` ("clean" = no problem)."""
    @row(name, expect)
    def _(): return first(migrate.validate_bytes(raw if isinstance(raw, bytes) else raw.encode("utf-8")))


# ---- text and lexing (class A)
static("s-bom", b"\xef\xbb\xbfPRAGMA user_version=9;\n", "BOM")
static("s-nul", b"CREATE TABLE a(x INTEGER) STRICT;\n\x00CREATE TABLE b(x INTEGER) STRICT;\n", "CONTROL")
static("s-c1-control", "\u0085PRAGMA user_version=9;\n", "CONTROL")
static("s-lone-cr", b"-- c\rCREATE TABLE t(x INTEGER) STRICT;\n", "LONE-CR")
static("s-crlf-ok", b"CREATE TABLE a(x INTEGER) STRICT;\r\nCREATE TABLE b(x INTEGER) STRICT;\r\n", "clean")
static("s-formfeed-ok", b"CREATE TABLE a(x INTEGER) STRICT;\f\nCREATE TABLE b(x INTEGER) STRICT;\n", "clean")
static("s-unterminated-comment", T1 + "/* oops\nCREATE TABLE b(x INTEGER) STRICT;\n", "unterminated /* comment")
static("s-unterminated-string", "INSERT INTO a VALUES ('x);\n", "unterminated string")
static("s-illegal-char", T1 + "\\\n", "LEXICAL")
static("s-bad-utf8", b"CREATE TABLE a(x INTEGER) STRICT;\n\xff\n", "ENCODING")
static("s-no-terminator", "CREATE TABLE a(x INTEGER) STRICT", "incomplete statement")
static("s-empty-file", "-- nothing here\n", "EMPTY")
static("s-two-per-line", T1.rstrip("\n") + " COMMIT;\n", "COMMIT is a transaction statement")
static("s-after-trigger", "CREATE TRIGGER g AFTER INSERT ON a BEGIN SELECT 1; END; PRAGMA user_version = 9;\n", "PRAGMA is refused")
static("s-semicolon-in-comment", "/* ; */ COMMIT;\n", "COMMIT is a transaction statement")
static("s-semicolon-in-string", "INSERT INTO a VALUES (';'); COMMIT;\n", "COMMIT is a transaction statement")
static("s-semicolon-in-bracket-name", "CREATE TABLE [a;b](x INTEGER) STRICT; COMMIT;\n", "COMMIT is a transaction statement")
static("s-semicolon-in-dq-name", 'CREATE TABLE "a;b"(x INTEGER) STRICT; COMMIT;\n', "COMMIT is a transaction statement")
static("s-trigger-body-ok", T1 + "CREATE TRIGGER g AFTER INSERT ON a BEGIN INSERT INTO a VALUES (1); DELETE FROM a WHERE x = 0; END;\n", "clean")
static("s-words-in-comments-strings-ok", "-- COMMIT; PRAGMA x\nCREATE TABLE a(x TEXT DEFAULT 'COMMIT; BEGIN; ATTACH') STRICT; /* ROLLBACK */\n", "clean")


@row("s-split-engine-disagreement", "lexer disagreement")
def _():
    real, P.lex = P.lex, (lambda text: ([("p", ";", text.rindex(";"))], []))      # a lexer that sees only the last `;`
    try: P.split("COMMIT; CREATE TABLE a(x INTEGER) STRICT;")
    except ValueError as e: return str(e)
    finally: P.lex = real
    return "no refusal"


# ---- closed world (class B)
static("s-temp-table", "CREATE TEMP TABLE a(x);\n", "TEMP-OBJECT")
static("s-temp-trigger", T1 + "CREATE TEMP TRIGGER g AFTER INSERT ON a BEGIN SELECT 1; END;\n", "TEMP-OBJECT")
static("s-virtual", "CREATE VIRTUAL TABLE v USING fts5(a);\n", "VIRTUAL-TABLE")
static("s-select", "SELECT 1;\n", "SELECT: line 1")
static("s-with-select", "WITH x AS (SELECT 1) SELECT * FROM x;\n", "SELECT: line 1")
static("s-with-insert-ok", T1 + "WITH x AS (SELECT 1 AS q) INSERT INTO a SELECT q FROM x;\n", "clean")
static("s-analyze", "ANALYZE;\n", "ANALYZE: line 1")
static("s-reindex", "REINDEX;\n", "REINDEX: line 1")
static("s-explain", "EXPLAIN PRAGMA writable_schema = 1;\n", "EXPLAIN: line 1")
static("s-unknown-head", "GRANT ALL;\n", "UNKNOWN-STATEMENT")
static("s-ledger-update", "UPDATE schema_migrations SET checksum = 'x';\n", "LEDGER: line 1")
static("s-ledger-quoted", 'DELETE FROM "Schema_Migrations";\n', "LEDGER: line 1")
static("s-sqlite-internal-name", "CREATE TABLE sqlite_x(a);\n", "LEDGER: line 1")
static("s-function-quoted-writefile", 'INSERT INTO a SELECT "writefile"(\'x\', \'y\');\n', "FUNCTION: line 1 uses writefile")
static("s-function-quoted-load-extension", 'INSERT INTO a SELECT "load_extension"(\'x\');\n', "load_extension is refused")
static("s-function-in-trigger-body", "CREATE TRIGGER g AFTER INSERT ON a BEGIN SELECT readfile('/x'); END;\n", "FUNCTION: line 1 uses readfile")
static("s-pragma-after-comment", "/* c */ -- d\nPRAGMA user_version = 9;\n", "PRAGMA is refused")
static("s-attach", "ATTACH DATABASE 'x.db' AS y;\n", "ATTACH is refused")
static("s-vacuum-into", "VACUUM INTO 'x.db';\n", "VACUUM is refused")
static("s-dot-command", ".read other.sql\n" + T1, "a dot command is refused")
# suppressions: one rule, one statement, a reason, counted; unknown / unused / reasonless / misplaced is a finding
static("s-suppress-ok", "-- policy-allow: SELECT checked by hand, no side effects\nSELECT 1;\n" + T1, "clean")
static("s-suppress-unknown-rule", "-- policy-allow: PRAGMA because\n" + T1, "unknown or unsuppressible rule PRAGMA")
static("s-suppress-unused", "-- policy-allow: SELECT because\n" + T1, "unused, the statement does not break SELECT")
static("s-suppress-no-reason", "-- policy-allow: SELECT\nSELECT 1;\n", "is not `-- policy-allow: RULE reason`")
static("s-suppress-after-last-statement", T1 + "-- policy-allow: SELECT x\n", "covers nothing")
static("s-suppress-not-alone-on-line", T1.rstrip("\n") + " -- policy-allow: SELECT x\nSELECT 1;\n", "must be alone on its line")
static("s-suppress-after-statement-start", "SELECT 1 -- policy-allow: SELECT x\n;\n", "must come before the statement")
static("s-suppress-covers-one-statement", "-- policy-allow: SELECT x\nSELECT 1;\nSELECT 2;\n", "SELECT: line 3")
static("s-suppress-wrong-rule", "-- policy-allow: ANALYZE x\nSELECT 1;\n", "unused, the statement does not break ANALYZE")


@row("s-suppress-counted-in-plan", "1 suppressed")
def _():
    probs, steps = migrate.plan("-- policy-allow: SELECT x\nSELECT 1;\n" + T1)
    return first(probs) if probs else "%d suppressed" % sum(1 for s in steps if s.suppressed)


# ---- the engine guard (primary control): statements run through the real engine under migrate_policy.Guard
def guarded(setup, sql, head, extra=frozenset()):
    c = sqlite3.connect(":memory:", isolation_level=None)
    for s in setup: c.execute(s)
    g = P.Guard(); g.head, g.extra = head, extra
    c.set_authorizer(g)
    try: c.execute(sql)
    except sqlite3.Error as e: return "refused" if g.denied else "engine error: %s" % e
    finally: c.set_authorizer(None)
    return "allowed"


BASE = ["CREATE TABLE a(x INTEGER) STRICT", "CREATE TABLE schema_migrations(version INTEGER PRIMARY KEY, name TEXT, checksum TEXT, applied_at INTEGER) STRICT",
        "CREATE TABLE s(id INTEGER PRIMARY KEY AUTOINCREMENT, y INT)", "INSERT INTO s(y) VALUES (1)"]


def guard_row(name, sql, head, expect, setup=BASE, extra=frozenset(), pre=()):
    @row(name, expect)
    def _():
        c_setup = list(setup) + list(pre)
        return guarded(c_setup, sql, head, extra)


guard_row("g-commit", "COMMIT", "COMMIT", "refused", pre=["BEGIN"])
guard_row("g-savepoint", "SAVEPOINT p", "SAVEPOINT", "refused")
guard_row("g-pragma", "PRAGMA user_version = 5", "PRAGMA", "refused")
guard_row("g-pragma-table-function", "INSERT INTO a SELECT cid FROM pragma_table_info('a')", "INSERT", "refused")
guard_row("g-attach", "ATTACH ':memory:' AS x", "ATTACH", "refused")
guard_row("g-load-extension", "INSERT INTO a SELECT load_extension('x')", "INSERT", "refused")
guard_row("g-function-allowed", "INSERT INTO a SELECT abs(-1)", "INSERT", "allowed")
guard_row("g-internal-function-outside-ddl", "INSERT INTO a SELECT sqlite_drop_column('x', 'y', 'z')", "INSERT", "refused")
guard_row("g-ledger-insert", "INSERT INTO schema_migrations VALUES (9, 'x', 'y', 1)", "INSERT", "refused")
guard_row("g-ledger-update", "UPDATE schema_migrations SET checksum = 'x'", "UPDATE", "refused")
guard_row("g-ledger-delete", "DELETE FROM schema_migrations", "DELETE", "refused")
guard_row("g-ledger-drop", "DROP TABLE schema_migrations", "DROP", "refused")
guard_row("g-ledger-alter", "ALTER TABLE schema_migrations RENAME TO gone", "ALTER", "refused")
guard_row("g-sqlite-sequence-write-in-dml", "UPDATE sqlite_sequence SET seq = 99", "UPDATE", "refused")
guard_row("g-create-temp-table", "CREATE TEMP TABLE t(x)", "CREATE", "refused")
guard_row("g-create-virtual-table", "CREATE VIRTUAL TABLE v USING dbstat", "CREATE", "refused")
guard_row("g-analyze", "ANALYZE", "ANALYZE", "refused", pre=["CREATE INDEX ix ON a(x)"])
guard_row("g-analyze-suppressed", "ANALYZE", "ANALYZE", "allowed", extra=P.EXTRA_FOR["ANALYZE"], pre=["CREATE INDEX ix ON a(x)"])
guard_row("g-reindex", "REINDEX", "REINDEX", "refused", pre=["CREATE INDEX ix ON a(x)"])
guard_row("g-reindex-suppressed", "REINDEX", "REINDEX", "allowed", extra=P.EXTRA_FOR["REINDEX"], pre=["CREATE INDEX ix ON a(x)"])
guard_row("g-create-index-ok", "CREATE INDEX i ON a(x)", "CREATE", "allowed")
guard_row("g-create-table-ok", "CREATE TABLE n(x INTEGER) STRICT", "CREATE", "allowed")
guard_row("g-alter-add-column-ok", "ALTER TABLE a ADD COLUMN z REAL", "ALTER", "allowed")
guard_row("g-alter-rename-ok", "ALTER TABLE a RENAME TO b", "ALTER", "allowed")
guard_row("g-drop-ok", "DROP TABLE s", "DROP", "allowed")
guard_row("g-select-in-dml-ok", "INSERT INTO a SELECT y FROM s", "INSERT", "allowed")


# ---- the apply step on the exact bytes (class C): runs apply_one against a real connection inside the runner's BEGIN IMMEDIATE
def applied(raw, seed=()):
    d = tempfile.mkdtemp(dir=TMP); db = d + "/t.db"
    c = sqlite3.connect(db, isolation_level=None)
    for s in seed: c.execute(s)
    c.execute("BEGIN IMMEDIATE"); c.execute(migrate.LEDGER)
    try: migrate.apply_one(c, 1, "0001_x.sql", raw)
    except SystemExit as e: msg = str(e.code)
    else: msg = "applied"
    names = {r[0] for r in c.execute("SELECT name FROM sqlite_schema")}
    try: led = c.execute("SELECT count(*) FROM schema_migrations").fetchone()[0]
    except sqlite3.OperationalError: led = 0              # a rolled-back file takes the ledger table the same transaction created with it
    try: c.execute("ROLLBACK")
    except sqlite3.Error: pass
    c.close()
    return msg, names, led


@row("a-apply-time-validation", "transaction statement")
def _():
    msg, names, led = applied(b"CREATE TABLE a(x INTEGER) STRICT;\nCOMMIT;\n")      # what files() saw may have changed: apply_one validates the bytes it runs
    return "transaction statement" if "transaction statement" in msg and "a" not in names and led == 0 else "%s %s %d" % (msg[:70], sorted(names), led)


@row("a-failing-second-statement-rolls-back-first-and-ledger", "rolled back, nothing left")
def _():
    msg, names, led = applied(b"CREATE TABLE a(x INTEGER) STRICT;\nINSERT INTO nosuch VALUES (1);\n")
    return "rolled back, nothing left" if "rolled back" in msg and "a" not in names and led == 0 else "%s %s %d" % (msg[:70], sorted(names), led)


@row("a-engine-guard-reported", "refused by the engine guard")
def _():
    msg, _n, _l = applied(b"CREATE TABLE a(x INTEGER) STRICT;\nCREATE TABLE b AS SELECT * FROM pragma_table_info('a');\n")
    return "refused by the engine guard" if "refused by the engine guard" in msg else msg[:90]


@row("a-suppressed-reindex-and-analyze-apply", "applied")
def _():
    msg, names, led = applied(b"CREATE INDEX ix ON a(x);\n-- policy-allow: REINDEX the collation changed\nREINDEX ix;\n-- policy-allow: ANALYZE refresh the planner statistics\nANALYZE;\n", seed=["CREATE TABLE a(x INTEGER) STRICT"])
    return msg if msg != "applied" else ("applied" if led == 1 else "ledger %d" % led)


@row("a-ledger-row-and-user-version-written-once", "ok")
def _():
    msg, names, led = applied(b"CREATE TABLE a(x INTEGER) STRICT;\n")
    return "ok" if msg == "applied" and "a" in names and led == 1 else "%s %s %d" % (msg[:70], sorted(names), led)


# ---- the connection and its path (classes B, D)
def path_row(name, p, expect):
    @row(name, expect)
    def _():
        got = P.db_path_problem(p)
        return "accepted" if got is None else ("refused" if expect == "refused" else got[:60])


path_row("p-empty", "", "refused"); path_row("p-blank", "   ", "refused"); path_row("p-memory", ":memory:", "refused")
path_row("p-uri", "file:x.db?mode=memory", "refused"); path_row("p-uri-vfs", "file:x.db?vfs=unix-none", "refused"); path_row("p-uri-upper", "FILE:x.db", "refused")
path_row("p-nul", "/tmp/x\x00y.db", "refused"); path_row("p-directory", "/tmp", "refused"); path_row("p-parent-missing", "/nonexistent-dir-zz/x.db", "refused")
path_row("p-plain-ok", "/tmp/policy-driver-ok.db", "accepted")


def pragma_row(name, line, expect):
    @row(name, expect)
    def _():
        got = P.pragma_file_problem(line)
        return "accepted" if got is None else "refused"


pragma_row("pr-attach", "ATTACH DATABASE '/tmp/x.db' AS y;", "refused")
pragma_row("pr-attach-then-pragma", "ATTACH DATABASE 'x' AS y; PRAGMA busy_timeout = 5000;", "refused")
pragma_row("pr-writable-schema", "PRAGMA writable_schema = ON;", "refused")
pragma_row("pr-foreign-keys-off", "PRAGMA foreign_keys = OFF;", "refused")
pragma_row("pr-ok", "PRAGMA busy_timeout = 5000;", "accepted")


def harden_row(name, probe, expect):
    @row(name, expect)
    def _():
        c = sqlite3.connect(os.path.join(TMP, name + ".db"), isolation_level=None)
        c.execute("CREATE TABLE q(a)")
        return probe(c)


def _defensive(c):
    c.enable_load_extension(False)
    migrate.P.harden(c)
    try: c.execute("PRAGMA writable_schema = ON"); c.execute("UPDATE sqlite_master SET sql = 'CREATE TABLE q(a, b)' WHERE name = 'q'")
    except sqlite3.Error: return "refused"
    return "schema rewritten"


def _attach(c):
    migrate.P.harden(c)
    try: c.execute("ATTACH ':memory:' AS x")
    except sqlite3.Error: return "refused"
    return "attached"


def _ext(c):
    c.enable_load_extension(True)
    migrate.P.harden(c)
    try: c.execute("SELECT load_extension('/nonexistent/x')")
    except sqlite3.Error as e: return "refused" if "not authorized" in str(e) else "tried to load: %s" % e
    return "loaded"


harden_row("h-defensive-blocks-writable-schema", _defensive, "refused")
harden_row("h-attach-limit-zero", _attach, "refused")
harden_row("h-load-extension-disabled", _ext, "refused")


# ---- the directory (classes C, F)
def dir_row(name, entries, expect, links=(), sub=""):
    @row(name, expect)
    def _():
        d = tempfile.mkdtemp(dir=TMP)
        for n, body in entries.items():
            if body is None: os.mkdir(os.path.join(d, n))
            else: open(os.path.join(d, n), "wb").write(body)
        for n, target in links: os.symlink(target, os.path.join(d, n))
        try: migrate.files(d + sub)
        except SystemExit as e:
            m = str(e.code); tag = " [self-error]" if isinstance(e, migrate.SelfError) else ""
            for k in ("no migration files", "bad file name", "not a regular file", "duplicate", "contiguous", "does not exist"):
                if k in m: return k + tag
            return m[:80] + tag
        return "ok"


dir_row("d-ok-with-readme", {"0001_a.sql": T1.encode(), "README.md": b"x"}, "ok")
dir_row("d-empty", {}, "no migration files")
dir_row("d-stray-upper-case-sql", {"0001_a.sql": T1.encode(), "0002_b.SQL": T1.encode()}, "bad file name")
dir_row("d-stray-bak", {"0001_a.sql": T1.encode(), "0002_b.sql.bak": T1.encode()}, "bad file name")
dir_row("d-stray-newline-name", {"0001_a.sql\n": T1.encode()}, "bad file name")
dir_row("d-directory-named-like-a-migration", {"0001_a.sql": None}, "not a regular file")
dir_row("d-symlink-named-like-a-migration", {"target.txt": b"x"}, "not a regular file", links=[("0001_a.sql", "target.txt")])
dir_row("d-gap", {"0001_a.sql": T1.encode(), "0003_c.sql": T1.encode()}, "contiguous")
dir_row("d-missing-directory", {}, "does not exist [self-error]", sub="/nope")


# ---- exit codes (class F): 0 clean, 1 findings, 2 self-error
def run_exit(args, files=None, beside=None):
    d = tempfile.mkdtemp(dir=TMP)
    md = d + "/m"; os.mkdir(md)
    for n, b in (files or {}).items(): open(md + "/" + n, "wb").write(b)
    for n, b in (beside or {}).items(): open(d + "/" + n, "wb").write(b)
    argv = [a.replace("@DB", d + "/t.db").replace("@DIR", md).replace("@D", d) for a in args]
    r = subprocess.run([sys.executable, "-I", "-B", B + "/migrate.py"] + argv, capture_output=True, text=True)
    return r.returncode


PRAG = TREE + "/sqlite/pragmas.sql"
for name, args, files, rc in (("x-clean-is-0", ["@DB", "--dir", "@DIR", "--pragmas", PRAG], {"0001_a.sql": T1.encode()}, 0),
                              ("x-refusal-is-1", ["@DB", "--dir", "@DIR", "--pragmas", PRAG], {"0001_a.sql": b"COMMIT;\n"}, 1),
                              ("x-bad-utf8-is-1", ["@DB", "--dir", "@DIR", "--pragmas", PRAG], {"0001_a.sql": b"\xff;\n"}, 1),
                              ("x-empty-db-path-is-2", ["", "--dir", "@DIR", "--pragmas", PRAG], {"0001_a.sql": T1.encode()}, 2),
                              ("x-missing-dir-is-2", ["@DB", "--dir", "@DIR/nope", "--pragmas", PRAG], {"0001_a.sql": T1.encode()}, 2),
                              ("x-missing-pragma-file-is-2", ["@DB", "--dir", "@DIR", "--pragmas", "@DIR/none.sql"], {"0001_a.sql": T1.encode()}, 2),
                              ("x-pragma-file-attach-is-2", ["@DB", "--dir", "@DIR", "--pragmas", "@D/p.sql"], {"0001_a.sql": T1.encode()}, 2),
                              ("x-usage-is-2", ["@DB", "--bogus"], {"0001_a.sql": T1.encode()}, 2)):
    def mk(name=name, args=args, files=files, rc=rc):
        @row(name, "rc %d" % rc)
        def _(): return "rc %d" % run_exit(args, files, {"p.sql": b"PRAGMA busy_timeout = 5000;\nATTACH DATABASE 'x' AS y;\n"})
    mk()

# ---- engine limits (class: resource bounds). Each limit is read back from the engine, and an input between our value and SQLite's default is refused by the ENGINE.
LIMIT_WANT = {"LENGTH": 16777216, "SQL_LENGTH": 4194304, "COMPOUND_SELECT": 100, "EXPR_DEPTH": 200, "VDBE_OP": 100000, "FUNCTION_ARG": 32,
              "LIKE_PATTERN_LENGTH": 10000, "TRIGGER_DEPTH": 100, "WORKER_THREADS": 0, "ATTACHED": 0}


def limit_row(name, want):
    @row("l-" + name.lower().replace("_", "-"), "ok")
    def _():
        c = sqlite3.connect(":memory:", isolation_level=None); P.harden(c, P.Budget())
        got = c.getlimit(getattr(sqlite3, "SQLITE_LIMIT_" + name))
        return "ok" if got == want else "limit %s is %d, want %d" % (name, got, want)


for _n, _v in LIMIT_WANT.items(): limit_row(_n, _v)


def over_limit_row(name, sql, trigger=False):
    @row("l-refused-" + name, "refused")
    def _():
        c = sqlite3.connect(":memory:", isolation_level=None); P.harden(c, P.Budget()); c.execute("CREATE TABLE t(a)")
        if trigger:
            c.execute("PRAGMA recursive_triggers = ON"); c.execute("CREATE TRIGGER g AFTER INSERT ON t WHEN new.a < 500 BEGIN INSERT INTO t VALUES (new.a + 1); END")
        try: c.execute(sql() if callable(sql) else sql).fetchall()
        except Exception: return "refused"                    # the engine's own refusal (python raises MemoryError for the op-count limit)
        return "allowed"


over_limit_row("length", "SELECT randomblob(20000000)")
over_limit_row("sql-length", lambda: "SELECT '" + "a" * (5 * 1024 * 1024) + "'")
over_limit_row("compound-select", " UNION ALL ".join(["SELECT 1"] * 200))
over_limit_row("expr-depth", "SELECT " + "+".join(["1"] * 400))
over_limit_row("vdbe-op", "INSERT INTO t VALUES " + ",".join("(%d)" % i for i in range(60000)))
over_limit_row("function-arg", "SELECT max(" + ",".join(["1"] * 40) + ")")
over_limit_row("like-pattern", "SELECT 'a' LIKE '" + "a" * 11000 + "'")
over_limit_row("trigger-depth", "INSERT INTO t VALUES (1)", trigger=True)


# ---- the three reviewer inputs and the budgets, through the real runner on a copy of a migrated database
def dump_hash(db):
    import hashlib
    c = sqlite3.connect(db); h = hashlib.sha256("\n".join(c.iterdump()).encode()).hexdigest(); ic = c.execute("PRAGMA integrity_check").fetchone()[0]; c.close()
    return h, ic


STARTUP = [0.0]


def runner_case(sqls, args=(), timeout=None):
    """Migrate the shipped files, then apply `sqls` (name -> text) as 0004..: -> (rc, seconds, stderr, ledger rows before/after, state unchanged)."""
    import shutil, time
    d = tempfile.mkdtemp(dir=TMP); md = d + "/m"; shutil.copytree(TREE + "/sqlite/migrations", md); db = d + "/t.db"
    base = [sys.executable, "-I", "-B", B + "/migrate.py", db, "--dir", md, "--pragmas", PRAG]
    t_start = time.monotonic(); assert subprocess.run(base, capture_output=True).returncode == 0
    STARTUP[0] = time.monotonic() - t_start                  # what a full migrate of the shipped files costs on THIS machine right now (CPU share, load)
    for k, (n, text) in enumerate(sqls.items()): open("%s/%04d_%s.sql" % (md, 4 + k, n), "w").write(text)
    before = dump_hash(db); t0 = time.monotonic()
    timeout = timeout or max(30, 60 * STARTUP[0])                # scaled from what this machine just took for the shipped files: a starved CPU gets a proportionally longer wall, the outcome tag is what is asserted
    try: r = subprocess.run(base + list(args), capture_output=True, text=True, timeout=timeout); rc, err = r.returncode, r.stderr + r.stdout
    except subprocess.TimeoutExpired: rc, err = "TIMEOUT", ""
    secs = time.monotonic() - t0; after = dump_hash(db)
    c = sqlite3.connect(db); led = c.execute("SELECT count(*) FROM schema_migrations").fetchone()[0]; c.close()
    size = os.path.getsize(db); shutil.rmtree(d, ignore_errors=True)       # a small tmpfs must not fill up with the scratch of finished rows
    return rc, secs, err, led, before == after, size


def refused_unchanged(name, sqls, args, why, limit_s):
    @row(name, "refused, unchanged")
    def _():
        rc, secs, err, led, same, _sz = runner_case(sqls, args)
        if rc != 1 or why not in err or led != 3 or not same or secs > limit_s + 4 * STARTUP[0]: return "rc=%s %.1fs ledger=%d unchanged=%s want %r in %r" % (rc, secs, led, same, why, err[-100:])
        return "refused, unchanged"


# the runaway that does NOT grow the database (so a mutant without the budget burns CPU until the row's timeout, never the disk), and the reviewer's own input,
# which grows it (heavy: run on the real tree only, a mutant is never asked to fill a disk with it)
RUNAWAY = "CREATE TABLE z (a INTEGER);\nINSERT INTO z SELECT count(*) FROM (WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM c) SELECT x FROM c);\n"
refused_unchanged("r-runaway-recursive-cte-ends-in-budget", {"z": RUNAWAY}, ["--max-seconds", "2"], "BUDGET", 2 + 6)
REVIEWER = "CREATE TABLE z (a INTEGER);\nINSERT INTO z WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM c) SELECT x FROM c;\n"
@row("r-reviewer-insert-cte-ends-in-budget", "refused, unchanged")
def _():
    import shutil
    allow = max(4, min(512, shutil.disk_usage(TMP).free // (4 * 1048576)))        # scaled from the space this run really has: the ceiling, not the disk, must be what ends it
    rc, secs, err, led, same, _sz = runner_case({"z": REVIEWER}, ["--max-seconds", "2", "--max-growth-mb", str(allow)])
    ok = rc == 1 and ("BUDGET" in err or "GROWTH" in err) and led == 3 and same and secs <= 2 + 6 + 4 * STARTUP[0]
    return "refused, unchanged" if ok else "rc=%s %.1fs ledger=%d unchanged=%s allowance=%d %r" % (rc, secs, led, same, allow, err[-100:])
refused_unchanged("r-randomblob-900mb-refused", {"z": "CREATE TABLE z (a BLOB);\nINSERT INTO z SELECT randomblob(900000000);\n"}, [], "string or blob too big", 10)
refused_unchanged("r-printf-900mb-refused-when-column-not-null", {"z": "CREATE TABLE z (a TEXT NOT NULL);\nINSERT INTO z SELECT printf('%.*c', 900000000, 'x');\n"}, [], "NOT NULL", 10)
refused_unchanged("r-growth-ceiling-rolls-back", {"z": "CREATE TABLE z (a BLOB);\nINSERT INTO z SELECT randomblob(1000) FROM (WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM c WHERE x < 8000) SELECT x FROM c);\n"},
                  ["--max-growth-mb", "1"], "GROWTH", 10)


@row("r-printf-900mb-nullable-stays-small", "applied, small")
def _():
    rc, secs, err, led, same, size = runner_case({"z": "CREATE TABLE z (a TEXT);\nINSERT INTO z SELECT printf('%.*c', 900000000, 'x');\n"})
    return "applied, small" if rc == 0 and size < 2000000 and led == 4 else "rc=%s size=%d ledger=%d %s" % (rc, size, led, err[-80:])


@row("r-slow-but-legitimate-migration-applies", "applied")
def _():
    sql = "CREATE TABLE z (a INTEGER);\nINSERT INTO z WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM c WHERE x < 300000) SELECT x FROM c;\n"
    rc, secs, err, led, same, size = runner_case({"z": sql}, ["--max-seconds", "30"])
    return "applied" if rc == 0 and led == 4 and secs < 30 else "rc=%s %.1fs ledger=%d %s" % (rc, secs, led, err[-80:])


@row("r-growth-ceiling-is-per-file", "applied")
def _():
    one = lambda n: "CREATE TABLE z%s (a BLOB);\nINSERT INTO z%s SELECT randomblob(1000) FROM (WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM c WHERE x < 600) SELECT x FROM c);\n" % (n, n)
    rc, secs, err, led, same, size = runner_case({"a": one("a"), "b": one("b"), "c": one("c")}, ["--max-growth-mb", "1"])
    return "applied" if rc == 0 and led == 6 else "rc=%s ledger=%d %s" % (rc, led, err[-100:])


# ---- exit codes of the new paths
for name, args, rc in (("x-readonly-path-is-2", ["/proc/policy-ro.db", "--dir", "@DIR", "--pragmas", PRAG], 2),
                       ("x-budget-infinite-is-2", ["@DB", "--dir", "@DIR", "--pragmas", PRAG, "--max-seconds", "inf"], 2),
                       ("x-budget-not-a-number-is-2", ["@DB", "--dir", "@DIR", "--pragmas", PRAG, "--max-seconds", "soon"], 2),
                       ("x-budget-zero-is-2", ["@DB", "--dir", "@DIR", "--pragmas", PRAG, "--max-growth-mb", "0"], 2)):
    def mk2(name=name, args=args, rc=rc):
        @row(name, "rc %d" % rc)
        def _(): return "rc %d" % run_exit(args, {"0001_a.sql": T1.encode()})
    mk2()


def cli_row(name, exc, expect):
    @row(name, expect)
    def _():
        import contextlib, io
        def boom(argv): raise exc
        real, migrate.main = migrate.main, boom
        err = io.StringIO()
        try:
            with contextlib.redirect_stderr(err): rc = migrate.run_cli([])
        finally: migrate.main = real
        named = [w for w in ("OSError", "ValueError") if w in err.getvalue()] + (["sqlite"] if "database error" in err.getvalue() else [])
        return "rc %d %s" % (rc, named[0] if named else "unnamed")


cli_row("x-unexpected-oserror-is-2-and-named", OSError("boom"), "rc 2 OSError")
cli_row("x-unexpected-valueerror-is-2", ValueError("boom"), "rc 2 ValueError")
cli_row("x-database-error-is-1", sqlite3.OperationalError("boom"), "rc 1 sqlite")

# ---- no refusal prints an empty reason; each limit's refusal names itself (through the real runner)
def msg_row(name, body, want, tag=""):
    @row("r-message-" + name, "named")
    def _():
        rc, secs, err, led, same, _sz = runner_case({"z": "CREATE TABLE z (a);\nINSERT INTO z " + body + ";\n"})
        tail = err.strip().splitlines()[-1] if err.strip() else ""
        after = tail.split("rolled back:", 1)[1].strip() if "rolled back:" in tail else ""
        ok = rc == 1 and want in tail and after and (tag in tail) and led == 3 and same
        return "named" if ok else "rc=%s ledger=%d unchanged=%s want %r tag %r in %r" % (rc, led, same, want, tag, tail[-160:])


msg_row("in-list-80000", "SELECT 1 WHERE 1 IN (" + ",".join(str(i) for i in range(80000)) + ")", "exceeds the operation limit (100000), or the engine ran out of memory", "OP-LIMIT")
msg_row("length", "SELECT randomblob(20000000)", "string or blob too big")
msg_row("sql-length", "SELECT '" + "a" * (5 * 1024 * 1024) + "'", "query string is too large")
msg_row("compound-select", " UNION ALL ".join(["SELECT 1"] * 200), "too many terms in compound SELECT")
msg_row("expr-depth", "SELECT " + "+".join(["1"] * 400), "Expression tree is too large (maximum depth 200)")
msg_row("function-arg", "SELECT max(" + ",".join(["1"] * 40) + ")", "too many arguments on function max")
msg_row("like-pattern", "SELECT 1 WHERE 'a' LIKE '" + "a" * 11000 + "'", "LIKE or GLOB pattern too complex")


@row("r-reason-is-never-empty", "named")
def _():
    got = [migrate._reason(RuntimeError("")), migrate._reason(MemoryError()), migrate._reason(ValueError("  \n")), migrate._reason(OSError("x"))]
    want = ["RuntimeError (no message from the engine)", "MemoryError (no message from the engine)", "ValueError (no message from the engine)", "x"]
    return "named" if got == want else str(got)


EXACT = {"clean", "refused", "allowed", "accepted", "ok", "applied", "applied, small", "refused, unchanged", "named"}
for name, expect, fn in ROWS:
    if FAMILY and name.split("-")[0] != FAMILY: continue
    if FAMILY and name in HEAVY and name != KILL: continue
    try: got = fn()
    except Exception as e: got = "CRASH %s: %s" % (type(e).__name__, e)
    ok = got == expect if (expect in EXACT or expect.startswith("rc ")) else expect in got
    print("%s\t%s" % (name, "OK" if ok else "DIFF " + got.replace("\n", " ")[:120]))
import shutil
shutil.rmtree(TMP, ignore_errors=True)
