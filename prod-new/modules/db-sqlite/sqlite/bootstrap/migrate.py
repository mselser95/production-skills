#!/usr/bin/env python3
"""migrate.py DB [--dir MIGRATIONS_DIR] [--pragmas FILE]: forward-only migration runner, standard library only.

Applies pending NNNN_name.sql files in order. Each file runs statement by statement (isolation_level=None, so this
runner is the only thing that begins or ends a transaction; executescript is never used) inside one BEGIN IMMEDIATE
together with its ledger row and PRAGMA user_version. The ledger is read AFTER the write lock is taken, so two
migrators started together serialise and each file is applied once.
Refused before anything is applied: a gap, a duplicate or out-of-order number, an applied file whose SHA-256 changed,
an applied version with no file, a user_version that disagrees with the ledger, and any migration file that contains
BEGIN / COMMIT / END / ROLLBACK / SAVEPOINT / RELEASE, any PRAGMA, ATTACH, DETACH, VACUUM, a dot command or load_extension
(comments and string literals are ignored; a CREATE TRIGGER body may use BEGIN ... END).
Normal mode also refuses DROP TABLE of a table another table references (a cascade would delete the children).
A file whose FIRST line is `-- migrate: rebuild` runs in REBUILD mode: foreign_keys is OFF outside the transaction,
and before COMMIT the runner requires PRAGMA foreign_key_check to be empty. In BOTH modes every table must end with
at least the rows it started with, or the file must declare the loss (`-- migrate: may-delete TABLE`; in normal mode a
DELETE/UPDATE/DROP statement naming the table also counts); otherwise ROLLBACK. foreign_keys is switched back ON afterwards.
BUSY/LOCKED on open, journal switch and the first BEGIN IMMEDIATE are retried with backoff for at most 30 s, then a clean error.
After applying, runs foreign_key_check and integrity_check; any row is a failure (exit 1). Exit 2 = usage."""
import hashlib, os, random, re, sqlite3, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
LEDGER = ("CREATE TABLE IF NOT EXISTS schema_migrations ("
          "version INTEGER PRIMARY KEY, name TEXT NOT NULL, checksum TEXT NOT NULL, applied_at INTEGER NOT NULL) STRICT")
NAME = re.compile(r"^(\d{4})_[a-z0-9_]+\.sql$")
TXN_WORDS = {"BEGIN", "COMMIT", "END", "ROLLBACK", "SAVEPOINT", "RELEASE"}
REBUILD_DIRECTIVE = "-- migrate: rebuild"


def tokens(sql):
    """Tokenise SQL into (kind, text): kind w=bare word, i=quoted identifier ("x" `x` [x]), s=string literal, p=punctuation.
    Comments are dropped. Single quotes are strings; double quotes, backticks and brackets are identifiers."""
    out, i, n = [], 0, len(sql)
    while i < n:
        c = sql[i]
        if c.isspace(): i += 1
        elif sql.startswith("--", i):
            j = sql.find("\n", i); i = n if j < 0 else j + 1
        elif sql.startswith("/*", i):
            j = sql.find("*/", i + 2); i = n if j < 0 else j + 2
        elif c in "'\"`":
            j = i + 1
            while j < n:
                if sql[j] == c:
                    if j + 1 < n and sql[j + 1] == c: j += 2; continue
                    break
                j += 1
            out.append(("s" if c == "'" else "i", sql[i + 1:j].replace(c + c, c))); i = j + 1
        elif c == "[":
            j = sql.find("]", i); j = n if j < 0 else j
            out.append(("i", sql[i + 1:j])); i = j + 1
        elif c.isalnum() or c == "_":
            j = i
            while j < n and (sql[j].isalnum() or sql[j] == "_"): j += 1
            out.append(("w", sql[i:j])); i = j
        else:
            out.append(("p", c)); i += 1
    return out


def split_statements(text):
    """Split at every `;` that completes a statement (strings, comments and CREATE TRIGGER bodies handled by SQLite itself),
    so several statements on one line are separate statements too."""
    buf, out = "", []
    for ch in text:
        buf += ch
        if ch == ";" and sqlite3.complete_statement(buf):
            out.append(buf); buf = ""
    if tokens(buf): raise ValueError("incomplete statement at end of file")
    return out


def ident(tk, j):
    """Parse `[schema .] name` at tk[j]; returns (name, next index) or (None, j). Handles bare, "x", `x` and [x] names."""
    if j >= len(tk) or tk[j][0] not in ("w", "i"): return None, j
    name = tk[j][1]; j += 1
    if j + 1 < len(tk) and tk[j] == ("p", ".") and tk[j + 1][0] in ("w", "i"): name, j = tk[j + 1][1], j + 2
    return name, j


def dropped_tables(text):
    """Lower-cased names of every table a `DROP TABLE [IF EXISTS] [schema.]name` in `text` drops (one parser for runner and check)."""
    tk = tokens(text); out = []
    for k in range(len(tk) - 1):
        if tk[k][0] == "w" and tk[k][1].upper() == "DROP" and tk[k + 1][0] == "w" and tk[k + 1][1].upper() == "TABLE":
            j = k + 2
            if j + 1 < len(tk) and tk[j][0] == "w" and tk[j][1].upper() == "IF" and tk[j + 1][0] == "w" and tk[j + 1][1].upper() == "EXISTS": j += 2
            name, _ = ident(tk, j)
            if name: out.append(name.lower())
    return out


def validate_file(text):
    """Static rules for one migration file; returns a list of problems (empty = fine). Shared with sqlite-check.sh.
    Refused: transaction statements, every PRAGMA (the runner owns foreign_keys and user_version), ATTACH, DETACH, VACUUM,
    dot commands, load_extension. A CREATE TRIGGER body may use BEGIN ... END."""
    probs = directive_problems(text)
    try: stmts = split_statements(text)
    except ValueError as e: return [str(e)]
    for st in stmts:
        tk = tokens(st)
        if not tk: continue
        first = tk[0][1].upper() if tk[0][0] == "w" else ""
        if first in TXN_WORDS: probs.append("%s is a transaction statement: the runner owns the transaction" % first)
        elif first == "PRAGMA": probs.append("PRAGMA is refused in migration files (the runner owns foreign_keys and user_version; use `-- migrate: rebuild`)")
        elif first in ("ATTACH", "DETACH", "VACUUM"): probs.append("%s is refused in migration files (it reaches outside the one database or cannot run in a transaction)" % first)
        elif tk[0] == ("p", "."): probs.append("a dot command is refused: migration files are plain SQL")
        if any(t[0] == "w" and t[1].lower() == "load_extension" for t in tk): probs.append("load_extension is refused in migration files")
    return probs


VALID_DIRECTIVES = ("valid directives: `-- migrate: rebuild` (line 1 only) and `-- migrate: may-delete TABLE` "
                    "(one table per line, in the leading comment block only)")


def directive_problems(text):
    """Every line starting `-- migrate:` must be a valid directive in the leading block (rebuild on line 1 only, may-delete with exactly one
    table name); any other such line, or one outside the leading block, is an error so nobody believes it took effect."""
    probs, lead = [], True
    for n, raw in enumerate(text.split("\n")):
        l = raw.strip()
        if not l.startswith("-- migrate:"):
            lead = False; continue
        body = l[len("-- migrate:"):].split()
        if not lead: probs.append("line %d `%s` is outside the leading comment block, so it has no effect; %s" % (n + 1, l, VALID_DIRECTIVES))
        elif body and body[0].lower() == "rebuild" and len(body) == 1:
            if n != 0: probs.append("line %d `%s`: rebuild must be the FIRST line of the file" % (n + 1, l))
        elif body and body[0].lower() == "may-delete" and len(body) == 2 and "," not in body[1]: pass
        elif body and body[0].lower() == "may-delete": probs.append("line %d `%s`: may-delete takes exactly one table, one per line (a comma list is not supported)" % (n + 1, l))
        else: probs.append("line %d `%s` is not a known directive; %s" % (n + 1, l, VALID_DIRECTIVES))
    return probs


def directives(text):
    """(rebuild, may_delete) of a file that passed directive_problems()."""
    lines = text.split("\n"); rebuild = lines[0].strip().lower() == REBUILD_DIRECTIVE; md = set()
    for l in lines:
        l = l.strip()
        if not l.startswith("-- migrate:"): break
        w = l[len("-- migrate:"):].split()
        if len(w) == 2 and w[0].lower() == "may-delete": md.add(w[1].strip('"`[]').lower())
    return rebuild, md


def is_rebuild(text): return directives(text)[0]


def names_in(text):
    return {t[1].lower() for t in tokens(text) if t[0] in ("w", "i")}


HEAD_WORDS = ("DELETE", "INSERT", "REPLACE", "UPDATE", "SELECT")


def exempt_targets(text):
    """Tables a normal-mode file may legitimately shrink WITHOUT a directive: only the direct TARGET of `DELETE FROM t`,
    `DROP TABLE [IF EXISTS] t`, `REPLACE INTO t` and `INSERT OR REPLACE INTO t` (a leading WITH clause is skipped). UPDATE, names in
    subqueries, CTEs, trigger bodies and comments exempt nothing."""
    out = set()
    for st in split_statements(text):
        tk = tokens(st); i = 0; depth = 0
        if tk and tk[0][0] == "w" and tk[0][1].upper() == "WITH":
            while i < len(tk):
                if tk[i] == ("p", "("): depth += 1
                elif tk[i] == ("p", ")"): depth -= 1
                elif depth == 0 and i > 0 and tk[i][0] == "w" and tk[i][1].upper() in HEAD_WORDS: break
                i += 1
        w = [t[1].upper() if t[0] == "w" else "" for t in tk]
        j = None
        if w[i:i + 2] == ["DELETE", "FROM"]: j = i + 2
        elif w[i:i + 2] == ["REPLACE", "INTO"]: j = i + 2
        elif w[i:i + 4] == ["INSERT", "OR", "REPLACE", "INTO"]: j = i + 4
        elif w[i:i + 2] == ["DROP", "TABLE"]:
            j = i + 2
            if w[j:j + 2] == ["IF", "EXISTS"]: j += 2
        if j is not None:
            name, _ = ident(tk, j)
            if name: out.add(name.lower())
    return out


def load_pragmas(path):
    out = []
    for line in open(path, encoding="utf-8"):
        s = line.split("--")[0].strip()
        if s: out.append(s)
    return out


def retry(fn, what, limit=30.0):
    """Run fn(); on SQLITE_BUSY/LOCKED back off (jittered, capped at 1 s) for at most `limit` seconds, then a clean error."""
    t0, delay = time.time(), 0.02
    while True:
        try: return fn()
        except sqlite3.OperationalError as e:
            if not any(w in str(e).lower() for w in ("locked", "busy")): raise
            if time.time() - t0 > limit: raise SystemExit("migrate: %s: the database stayed locked for %d s (%s)" % (what, limit, e))
            time.sleep(delay * (0.5 + random.random())); delay = min(delay * 2, 1.0)


def files(mdir):
    found = []
    for f in sorted(os.listdir(mdir)):
        if f.endswith(".sql"):
            m = NAME.match(f)
            if not m: raise SystemExit("migrate: bad file name %s (want NNNN_name.sql)" % f)
            found.append((int(m.group(1)), f))
    nums = [n for n, _ in found]
    if len(set(nums)) != len(nums): raise SystemExit("migrate: duplicate migration number")
    if nums != list(range(1, len(nums) + 1)): raise SystemExit("migrate: numbers must be contiguous from 0001, got %s" % nums)
    for _, f in found:
        for p in validate_file(open(os.path.join(mdir, f), encoding="utf-8").read()):
            raise SystemExit("migrate: %s: %s" % (f, p))
    return found


def read_ledger(conn, fl, mdir):
    applied = {v: (n, c) for v, n, c in conn.execute("SELECT version, name, checksum FROM schema_migrations")}
    byver = dict(fl)
    for v, (n, c) in sorted(applied.items()):
        if v not in byver: raise SystemExit("migrate: version %d is applied but its file is missing" % v)
        if byver[v] != n: raise SystemExit("migrate: version %d was applied as %s, file is now %s" % (v, n, byver[v]))
        if hashlib.sha256(open(os.path.join(mdir, byver[v]), "rb").read()).hexdigest() != c:
            raise SystemExit("migrate: checksum changed for applied %s (forward-only: add a new file)" % byver[v])
    if sorted(applied) != list(range(1, len(applied) + 1)):
        raise SystemExit("migrate: applied versions are not a prefix of the files (out of order)")
    uv = conn.execute("PRAGMA user_version").fetchone()[0]
    if uv != len(applied): raise SystemExit("migrate: user_version %d disagrees with the ledger (%d applied)" % (uv, len(applied)))
    return applied


def table_counts(conn):
    names = [r[0] for r in conn.execute("SELECT name FROM sqlite_schema WHERE type='table' AND name NOT LIKE 'sqlite_%'")]
    return {n: conn.execute('SELECT count(*) FROM "%s"' % n.replace('"', '""')).fetchone()[0] for n in names}


def referenced_tables(conn):
    out = set()
    for (t,) in conn.execute("SELECT name FROM sqlite_schema WHERE type='table' AND name NOT LIKE 'sqlite_%'").fetchall():
        for row in conn.execute('PRAGMA foreign_key_list("%s")' % t.replace('"', '""')): out.add(row[2].lower())
    return out


def apply_one(conn, v, name, raw):
    text = raw.decode("utf-8"); rebuild, declared = directives(text)
    if not rebuild:
        hit = sorted(set(dropped_tables(text)) & referenced_tables(conn))
        if hit:
            raise SystemExit("migrate: %s drops table %s which a foreign key references; with foreign_keys ON the drop cascades "
                             "and deletes the children. Rebuild a table with `-- migrate: rebuild` as the first line (see migrations/README.md)" % (name, ", ".join(hit)))
    announced = exempt_targets(text)
    before = table_counts(conn)
    for t in sorted(declared - {k.lower() for k in before}):
        raise SystemExit("migrate: %s: `-- migrate: may-delete %s` names a table that does not exist before the file runs (existing tables: %s)" % (name, t, ", ".join(sorted(before)) or "none"))
    try:
        for st in split_statements(text): conn.execute(st)
        conn.execute("INSERT INTO schema_migrations (version, name, checksum, applied_at) VALUES (?,?,?,?)",
                     (v, name, hashlib.sha256(raw).hexdigest(), int(time.time())))
        conn.execute("PRAGMA user_version = %d" % v)
        if rebuild:
            viol = conn.execute("PRAGMA foreign_key_check").fetchall()
            if viol: raise RuntimeError("foreign_key_check found %d violation(s), first %s" % (len(viol), tuple(viol[0])))
        after = table_counts(conn)
        for t, n in before.items():
            gone = after.get(t, -1)          # -1: the table no longer exists
            # a loss is legal only when the author DECLARED it (may-delete), or, in normal mode, wrote a DELETE/UPDATE/DROP naming the table
            if gone < n and t.lower() not in declared and (rebuild or t.lower() not in announced):
                raise RuntimeError("table %s lost rows (%d -> %d) that the file did not declare: a cascade or a filtering copy. "
                                   "Declare an intended loss with `-- migrate: may-delete %s`" % (t, n, max(gone, 0), t))
        conn.execute("COMMIT")
    except BaseException as e:
        try: conn.execute("ROLLBACK")
        except sqlite3.Error: pass
        raise SystemExit("migrate: %s failed and was rolled back: %s" % (name, e))


def main(argv):
    if not argv or argv[0].startswith("-"):
        print(__doc__.split("\n")[0], file=sys.stderr); return 2
    db, mdir, prag = argv[0], os.path.join(HERE, "..", "migrations"), os.path.join(HERE, "..", "pragmas.sql")
    i = 1
    while i < len(argv):
        if argv[i] == "--dir" and i + 1 < len(argv): mdir = argv[i + 1]; i += 2
        elif argv[i] == "--pragmas" and i + 1 < len(argv): prag = argv[i + 1]; i += 2
        else: return 2
    fl = files(mdir)                      # static refusals first: nothing is touched when a file is bad
    conn = sqlite3.connect(db, isolation_level=None)
    for p in load_pragmas(prag): retry(lambda p=p: conn.execute(p).fetchall(), "open")
    while True:
        # peek (no lock) only to learn which mode the next file needs; the decision is re-made under the lock
        try: peek = {v for (v,) in retry(lambda: conn.execute("SELECT version FROM schema_migrations").fetchall(), "ledger read")}
        except sqlite3.OperationalError: peek = set()
        nxt = next(((v, n) for v, n in fl if v not in peek), None)
        rebuild = nxt is not None and is_rebuild(open(os.path.join(mdir, nxt[1]), encoding="utf-8").read())
        conn.execute("PRAGMA foreign_keys = %s" % ("OFF" if rebuild else "ON"))   # a no-op inside a transaction
        ready = os.environ.get("MIGRATE_TEST_READY_FILE")
        if ready: open(ready, "a").close()   # test-only hook, inert when unset: the ledger peek is done, the next call is the lock wait
        retry(lambda: conn.execute("BEGIN IMMEDIATE"), "write lock")
        if ready: open(ready + ".locked", "a").close()   # test-only: the write lock is HELD now (only reached after the holder released it)
        try:
            conn.execute(LEDGER)
            applied = read_ledger(conn, fl, mdir)
            todo = next(((v, n) for v, n in fl if v not in applied), None)
            if todo is None: conn.execute("COMMIT"); break
            if is_rebuild(open(os.path.join(mdir, todo[1]), encoding="utf-8").read()) != rebuild:
                conn.execute("ROLLBACK"); continue          # another migrator moved the ledger: redo with the right mode
        except BaseException:
            try: conn.execute("ROLLBACK")
            except sqlite3.Error: pass
            raise
        raw = open(os.path.join(mdir, todo[1]), "rb").read()
        apply_one(conn, todo[0], todo[1], raw)
        print("applied %s" % todo[1])
    conn.execute("PRAGMA foreign_keys = ON")
    bad = conn.execute("PRAGMA foreign_key_check").fetchall()
    if bad:
        print("migrate: foreign_key_check found %d violation(s)" % len(bad), file=sys.stderr); return 1
    ic = [r[0] for r in conn.execute("PRAGMA integrity_check")]
    if ic != ["ok"]:
        print("migrate: integrity_check: %s" % ic[:3], file=sys.stderr); return 1
    print("ok: schema version %d" % len(fl)); return 0


if __name__ == "__main__":
    sys.dont_write_bytecode = True
    try: sys.exit(main(sys.argv[1:]))
    except sqlite3.Error as e:
        print("migrate: database error: %s" % e, file=sys.stderr); sys.exit(1)
