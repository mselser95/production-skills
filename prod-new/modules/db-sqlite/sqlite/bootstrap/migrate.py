#!/usr/bin/env python3
"""migrate.py DB [--dir MIGRATIONS_DIR] [--pragmas FILE] [--max-seconds N] [--max-growth-mb N]: forward-only migration runner, standard library only.

Applies pending NNNN_name.sql files in order. Each file runs statement by statement (isolation_level=None, so this
runner is the only thing that begins or ends a transaction; executescript is never used) inside one BEGIN IMMEDIATE
together with its ledger row and PRAGMA user_version. The ledger is read AFTER the write lock is taken, so two
migrators started together serialise and each file is applied once.
Refused before anything is applied: a gap, a duplicate or out-of-order number, an applied file whose SHA-256 changed,
an applied version with no file, a user_version that disagrees with the ledger, a stray entry in the migrations directory, and any
migration file that is not on the closed statement allowlist (CREATE TABLE/INDEX/VIEW/TRIGGER, ALTER TABLE, DROP of those, INSERT, REPLACE,
UPDATE, DELETE): BEGIN / COMMIT / END / ROLLBACK / SAVEPOINT / RELEASE, any PRAGMA, ATTACH, DETACH, VACUUM, a dot command, TEMP objects, virtual
tables, a bare SELECT, ANALYZE, REINDEX, load_extension, the ledger or a sqlite_* name; a BOM, a control character, a lone CR, an unterminated
comment or quote (comments and string literals are otherwise ignored; a CREATE TRIGGER body may use BEGIN ... END). The same function judges the
bytes again at apply time and an sqlite3 authorizer (migrate_policy.Guard) refuses at run time whatever the engine would do beyond the allowlist.
Resource bounds per migration file: a wall-clock budget (--max-seconds, default 60, monotonic clock, enforced by a progress handler every 1000 VM
ops; expiry interrupts the statement, rolls the whole file back, records nothing and says BUDGET), growth of the database file (--max-growth-mb,
default 256: PRAGMA max_page_count = pages + allowance for the duration of the file; hitting it rolls back and says GROWTH), and the engine limits of
migrate_policy.LIMITS (string/blob 16 MiB, SQL text 4 MiB, compound select 100, expression depth 200, 100000 VDBE ops, 32 function args, LIKE pattern
10000, trigger depth 100, no worker threads, no ATTACH). Waiting for the write lock gives up after 30 s with a clean message (exit 1).
Exit codes: 0 applied, 1 a refusal or finding (a budget, growth or lock expiry included), 2 usage or self-error (bad database path or flag, a
database that cannot be opened for writing, unreadable file, broken install, any unexpected exception).
Normal mode also refuses DROP TABLE of a table another table references (a cascade would delete the children).
A file whose FIRST line is `-- migrate: rebuild` runs in REBUILD mode: foreign_keys is OFF outside the transaction,
and before COMMIT the runner requires PRAGMA foreign_key_check to be empty. In BOTH modes every table must end with
at least the rows it started with, or the file must declare the loss (`-- migrate: may-delete TABLE`; in normal mode a
DELETE/UPDATE/DROP statement naming the table also counts); otherwise ROLLBACK. foreign_keys is switched back ON afterwards.
BUSY/LOCKED on open, journal switch and the first BEGIN IMMEDIATE are retried with backoff for at most 30 s, then a clean error.
After applying, runs foreign_key_check and integrity_check; any row is a failure (exit 1). Exit 2 = usage."""
import collections, hashlib, importlib.util, os, random, re, sqlite3, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))


class SelfError(SystemExit):
    """The runner cannot do its job (bad path, unreadable file, broken install): exit 2, never confusable with a refusal (exit 1)."""


def _load_policy():
    path = os.path.join(HERE, "migrate_policy.py")           # by path, never by name: nothing on sys.path can shadow it
    keep, sys.dont_write_bytecode = sys.dont_write_bytecode, True     # a migration tree never holds a __pycache__
    try:
        spec = importlib.util.spec_from_file_location("migrate_policy", path); mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
    except (OSError, ImportError, SyntaxError) as e: raise SelfError("migrate: cannot load %s: %s" % (path, e))
    finally: sys.dont_write_bytecode = keep
    return mod


P = _load_policy()
Step = collections.namedtuple("Step", "sql head extra suppressed")   # one statement of a file: what to run, its kind, the engine actions one suppression allows, and whether one applies
LEDGER = ("CREATE TABLE IF NOT EXISTS schema_migrations ("
          "version INTEGER PRIMARY KEY, name TEXT NOT NULL, checksum TEXT NOT NULL, applied_at INTEGER NOT NULL) STRICT")
NAME = re.compile(r"(\d{4})_[a-z0-9_]+\.sql")   # used with fullmatch: `$` would also match before a trailing newline
TXN_WORDS = {"BEGIN", "COMMIT", "END", "ROLLBACK", "SAVEPOINT", "RELEASE"}
REBUILD_DIRECTIVE = "-- migrate: rebuild"


def tokens(sql):
    """Tokenise SQL into (kind, text): kind w=bare word or number, i=quoted identifier ("x" `x` [x]), s=string literal, p=punctuation.
    Comments are dropped. One lexer for the runner, the check and explain-check: migrate_policy.lex (SQLite's own lexical rules)."""
    return [P.legacy(t) for t in P.lex(sql)[0] if t[0] != "c"]


def split_statements(text):
    """Every statement of `text`, split where the ENGINE ends it (a CREATE TRIGGER body is one statement); see migrate_policy.split."""
    return [st.sql for st in P.split(text)[0]]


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


def head_of(tk):
    """(head, rule, message) of one statement's tokens (comments already dropped). The statement-head ALLOWLIST: a CREATE of a TABLE / INDEX /
    VIEW / TRIGGER, an ALTER TABLE, a DROP of one of those, INSERT / REPLACE / UPDATE / DELETE (also behind a WITH). Anything else is a named
    refusal. head is the guard's context; rule is None when the statement is allowed."""
    w = [t[1].upper() if t[0] == "w" else "" for t in tk] + ["", ""]
    f = w[0]
    if f == "CREATE":
        if w[1] in ("TEMP", "TEMPORARY"): return f, "TEMP-OBJECT", "CREATE TEMP is refused: a temporary object vanishes with the connection and is not part of the schema"
        if w[1] == "VIRTUAL": return f, "VIRTUAL-TABLE", "CREATE VIRTUAL TABLE is refused: a virtual table module can reach files and is not a STRICT table"
        if w[1 + (w[1] == "UNIQUE")] in ("TABLE", "INDEX", "VIEW", "TRIGGER"): return f, None, ""
    elif f == "ALTER" and w[1] == "TABLE": return f, None, ""
    elif f == "DROP" and w[1] in ("TABLE", "INDEX", "VIEW", "TRIGGER"): return f, None, ""
    elif f in ("INSERT", "REPLACE", "UPDATE", "DELETE"): return f, None, ""
    elif f == "WITH":
        depth = 0
        for t in tk[1:]:
            if t == ("p", "("): depth += 1
            elif t == ("p", ")"): depth -= 1
            elif depth == 0 and t[0] == "w" and t[1].upper() in ("INSERT", "REPLACE", "UPDATE", "DELETE"): return t[1].upper(), None, ""
            elif depth == 0 and t[0] == "w" and t[1].upper() == "SELECT": break
        return "SELECT", "SELECT", "a bare SELECT does nothing in a migration and a function in it can have side effects"
    elif f in ("SELECT", "VALUES"): return "SELECT", "SELECT", "a bare SELECT does nothing in a migration and a function in it can have side effects"
    elif f == "EXPLAIN": return f, "EXPLAIN", "EXPLAIN is refused: it executes nothing, so the file would be recorded as applied and do nothing"
    elif f in ("ANALYZE", "REINDEX"): return f, f, "%s rewrites planner statistics or an index outside the schema change" % f
    return f, "UNKNOWN-STATEMENT", "this statement is not one of the allowed ones (CREATE TABLE/INDEX/VIEW/TRIGGER, ALTER TABLE, DROP TABLE/INDEX/VIEW/TRIGGER, INSERT, REPLACE, UPDATE, DELETE)"


SUPPRESSION = re.compile(r"--\s*policy-allow:\s*([A-Z-]+)\s+(\S.*?)\s*\Z")


def plan(text):
    """-> (problems, steps): the ONE reading of a migration file. problems: [str] (empty = the file may run). steps: [Step] one
    per statement, exactly what the runner executes under the guard. validate_file, the runner's static pass, its apply-time pass and the
    module check all come through here."""
    probs = directive_problems(text)
    tp = P.text_problems(text)
    if tp: return probs + tp, []
    try: stmts, dangling = P.split(text)
    except ValueError as e: return [str(e)], []
    steps, real = [], 0
    for stm in stmts:
        st, tk = stm.sql, stm.toks
        if not tk: continue
        real += 1
        first = tk[0][1].upper() if tk[0][0] == "w" else ""
        head, rule, why = first, None, ""
        if first in TXN_WORDS: probs.append("%s is a transaction statement: the runner owns the transaction" % first)
        elif first == "PRAGMA": probs.append("PRAGMA is refused in migration files (the runner owns foreign_keys and user_version; use `-- migrate: rebuild`)")
        elif first in ("ATTACH", "DETACH", "VACUUM"): probs.append("%s is refused in migration files (it reaches outside the one database or cannot run in a transaction)" % first)
        elif tk[0] == ("p", "."): probs.append("a dot command is refused: migration files are plain SQL")
        else: head, rule, why = head_of(tk)
        if any(t[0] in ("w", "i") and t[1].lower() == "load_extension" for t in tk): probs.append("load_extension is refused in migration files")
        for t in tk:
            if t[0] in ("w", "i") and (t[1].lower() in LEDGER_TABLES or t[1].lower().startswith("sqlite_")):
                probs.append("LEDGER: line %d names `%s`: the migration ledger and SQLite's internal tables are the runner's, a migration never touches them" % (stm.line, t[1])); break
        for t in tk:
            if t[0] in ("w", "i") and t[1].lower() in FUNC_DENY_STATIC: probs.append("FUNCTION: line %d uses %s, which is refused in migration files" % (stm.line, t[1])); break
        extra = frozenset()
        sup = _suppression(text, stm, rule, probs)
        if rule is not None:
            if sup: extra = P.EXTRA_FOR[rule]
            else: probs.append("%s: line %d: %s%s" % (rule, stm.line, why, "" if rule not in P.SUPPRESSIBLE else " (one statement may be allowed with `-- policy-allow: %s reason` on the line before it)" % rule))
        steps.append(Step(st, head, extra, bool(sup)))
    for c in dangling:
        if "policy-allow" in c[1]: probs.append("SUPPRESSION: line %d: a `-- policy-allow:` after the last statement covers nothing" % (text.count("\n", 0, c[2]) + 1))
    if not real and not tp: probs.append("EMPTY: the file holds no statement: it would be recorded as applied and do nothing")
    return probs, steps


def _suppression(text, st, rule, probs):
    """The `-- policy-allow: RULE reason` comments of one statement; returns True when one valid suppression covers `rule`. Every other shape
    (unknown rule, no reason, not on its own line, not directly before the statement, covering a rule the statement does not break) is a problem."""
    hit = False
    for kind, ctext, pos in st.lead + st.later:
        if "policy-allow" not in ctext: continue
        line = text.count("\n", 0, st.start + pos) + 1
        m = SUPPRESSION.fullmatch(ctext.rstrip())
        ls = text.rfind("\n", 0, st.start + pos) + 1
        if (kind, ctext, pos) in st.later: probs.append("SUPPRESSION: line %d: a `-- policy-allow:` must come before the statement it covers" % line)
        elif text[ls:st.start + pos].strip(): probs.append("SUPPRESSION: line %d: a `-- policy-allow:` must be alone on its line" % line)
        elif not m: probs.append("SUPPRESSION: line %d: `%s` is not `-- policy-allow: RULE reason` (a reason is required)" % (line, ctext.strip()))
        elif m.group(1) not in P.SUPPRESSIBLE: probs.append("SUPPRESSION: line %d: unknown or unsuppressible rule %s (suppressible: %s)" % (line, m.group(1), ", ".join(P.SUPPRESSIBLE)))
        elif m.group(1) != rule: probs.append("SUPPRESSION: line %d: unused, the statement does not break %s" % (line, m.group(1)))
        else: hit = True
    return hit


def validate_file(text):
    """Static rules for one migration file; returns a list of problems (empty = fine). Shared with sqlite-check.sh.
    Refused: transaction statements, every PRAGMA (the runner owns foreign_keys and user_version), ATTACH, DETACH, VACUUM, dot commands,
    load_extension, and (closed world) every statement that is not on the head allowlist; see plan()."""
    return plan(text)[0]


def validate_bytes(raw):
    """validate_file over the bytes of a file, decoded strictly (no newline translation): the text the runner executes."""
    try: text = raw.decode("utf-8")
    except UnicodeDecodeError as e: return ["ENCODING: not valid UTF-8 (%s)" % e]
    return validate_file(text)


LEDGER_TABLES = P.LEDGER_NAMES
FUNC_DENY_STATIC = P.FUNC_DENY - {"load_extension"}   # load_extension has its own named line above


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
    try: lines = open(path, encoding="utf-8").read().splitlines()
    except (OSError, UnicodeError) as e: raise SelfError("migrate: cannot read the pragma file %s: %s" % (path, e))
    for line in lines:
        s = line.split("--")[0].strip()
        if not s: continue
        bad = P.pragma_file_problem(s)
        if bad: raise SelfError("migrate: pragma file %s: %s" % (path, bad))
        out.append(s)
    return out


def retry(fn, what, limit=30.0):
    """Run fn(); on SQLITE_BUSY/LOCKED back off (jittered, capped at 1 s) for at most `limit` seconds, then a clean error."""
    t0, delay = time.monotonic(), 0.02
    while True:
        try: return fn()
        except sqlite3.OperationalError as e:
            if not any(w in str(e).lower() for w in ("locked", "busy")): raise
            if time.monotonic() - t0 > limit: raise SystemExit("migrate: %s: the database stayed locked for %d s (%s)" % (what, limit, e))
            time.sleep(delay * (0.5 + random.random())); delay = min(delay * 2, 1.0)


def files(mdir):
    """The migration directory, closed world: only NNNN_name.sql regular files and README.md; anything else (a stray, a .SQL, a .bak, a
    directory or symlink named like a migration) is refused, and so is an empty directory. Every file is validated here, before anything runs."""
    if not os.path.isdir(mdir): raise SelfError("migrate: the migrations directory %s does not exist or is not a directory" % mdir)
    found = []
    for f in sorted(os.listdir(mdir)):
        full = os.path.join(mdir, f)
        if f == "README.md" and os.path.isfile(full): continue
        m = NAME.fullmatch(f)
        if not m: raise SystemExit("migrate: bad file name %r (want NNNN_name.sql; README.md is the only other entry allowed)" % f)
        if os.path.islink(full) or not os.path.isfile(full): raise SystemExit("migrate: %s is not a regular file (a directory or a symlink named like a migration)" % f)
        found.append((int(m.group(1)), f))
    if not found: raise SystemExit("migrate: no migration files in %s (a mistyped --dir would report success with nothing applied)" % mdir)
    nums = [n for n, _ in found]
    if len(set(nums)) != len(nums): raise SystemExit("migrate: duplicate migration number")
    if nums != list(range(1, len(nums) + 1)): raise SystemExit("migrate: numbers must be contiguous from 0001, got %s" % nums)
    for _, f in found:
        try: raw = open(os.path.join(mdir, f), "rb").read()
        except OSError as e: raise SelfError("migrate: cannot read %s: %s" % (f, e))
        for p in validate_bytes(raw):
            raise SystemExit("migrate: %s: %s" % (f, p))
    return found


def read_text(path):
    """A migration file's text exactly as it is executed (bytes, strict UTF-8, no newline translation)."""
    try: return open(path, "rb").read().decode("utf-8")
    except OSError as e: raise SelfError("migrate: cannot read %s: %s" % (path, e))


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


def plan_bytes(raw):
    """plan() over the bytes of a file: (problems, steps)."""
    try: text = raw.decode("utf-8")
    except UnicodeDecodeError as e: return ["ENCODING: not valid UTF-8 (%s)" % e], []
    return plan(text)


def _reason(e):
    """The text printed for a failure: never empty (an empty or whitespace-only engine message becomes the exception type and a note)."""
    r = str(e).strip()
    return r if r else "%s (no message from the engine)" % type(e).__name__


def _grow_ceiling(conn, growth_mb):
    """PRAGMA max_page_count for the duration of one file: current pages + the allowance. Returns the previous ceiling (restored by _restore_ceiling)."""
    if growth_mb is None: return None
    old = conn.execute("PRAGMA max_page_count").fetchone()[0]
    pages, size = conn.execute("PRAGMA page_count").fetchone()[0], conn.execute("PRAGMA page_size").fetchone()[0]
    conn.execute("PRAGMA max_page_count = %d" % min(old, pages + -(-int(growth_mb * 1048576) // size)))
    return old


def _restore_ceiling(conn, old):
    if old is not None: conn.execute("PRAGMA max_page_count = %d" % old)


def apply_one(conn, v, name, raw, budget=None):
    problems, steps = plan_bytes(raw)          # the apply-time pass over the exact bytes about to run (the file may have changed since files())
    if problems: raise SystemExit("migrate: %s: %s" % (name, problems[0]))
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
    guard = P.Guard(); ceiling = None
    try:
        if budget is not None:
            budget.arm()                                   # wall clock for this file: statements, ledger row, checks and COMMIT
            ceiling = _grow_ceiling(conn, budget.growth_mb)
        conn.set_authorizer(guard)
        for step in steps:
            guard.head, guard.extra = step.head, step.extra
            conn.execute(step.sql)
        conn.set_authorizer(None)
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
        if budget is not None: budget.disarm(); _restore_ceiling(conn, ceiling)
        if any(s.suppressed for s in steps): print("policy suppressions in %s: %d" % (name, sum(1 for s in steps if s.suppressed)))
    except BaseException as e:
        expired = budget is not None and budget.expired
        if budget is not None: budget.disarm()
        try: conn.set_authorizer(None)
        except sqlite3.Error: pass
        try: conn.execute("ROLLBACK")
        except sqlite3.Error: pass
        try: _restore_ceiling(conn, ceiling)
        except sqlite3.Error: pass
        if expired: raise SystemExit("migrate: BUDGET: %s ran past its %g s wall-clock budget (--max-seconds) and was interrupted and rolled back; nothing was recorded" % (name, budget.seconds))
        if isinstance(e, sqlite3.OperationalError) and "database or disk is full" in str(e) and ceiling is not None:
            raise SystemExit("migrate: GROWTH: %s failed and was rolled back: the database or disk is full (this file may grow the database by at most %g MiB, --max-growth-mb)" % (name, budget.growth_mb))
        if isinstance(e, MemoryError) and not str(e).strip():          # the engine's op-count limit reaches python as an empty MemoryError, exactly like a real out-of-memory: the message says both
            raise SystemExit("migrate: OP-LIMIT: %s failed and was rolled back: statement too large: its compiled program exceeds the operation limit (%d), or the engine ran out of memory (python raises the same empty MemoryError for both)" % (name, dict(P.LIMITS)["VDBE_OP"]))
        raise SystemExit("migrate: %s failed and was rolled back: %s%s" % (name, _reason(e), " (refused by the engine guard: %s)" % "; ".join(guard.denied) if guard.denied else ""))


def _positive(text, flag):
    try: v = float(text)
    except ValueError: raise SelfError("migrate: %s wants a positive number, got %r" % (flag, text))
    if not v > 0 or v == float("inf"): raise SelfError("migrate: %s wants a positive finite number, got %r" % (flag, text))
    return v


def main(argv):
    if not argv or argv[0].startswith("-"):
        print(__doc__.split("\n")[0], file=sys.stderr); return 2
    db, mdir, prag = argv[0], os.path.join(HERE, "..", "migrations"), os.path.join(HERE, "..", "pragmas.sql")
    bad = P.db_path_problem(db)
    if bad: raise SelfError("migrate: %s" % bad)
    i = 1; secs = grow = None
    while i < len(argv):
        if argv[i] == "--dir" and i + 1 < len(argv): mdir = argv[i + 1]; i += 2
        elif argv[i] == "--pragmas" and i + 1 < len(argv): prag = argv[i + 1]; i += 2
        elif argv[i] == "--max-seconds" and i + 1 < len(argv): secs = _positive(argv[i + 1], "--max-seconds"); i += 2
        elif argv[i] == "--max-growth-mb" and i + 1 < len(argv): grow = _positive(argv[i + 1], "--max-growth-mb"); i += 2
        else: return 2
    fl = files(mdir)                      # static refusals first: nothing is touched when a file is bad
    budget = P.Budget(secs, grow)
    pragmas = load_pragmas(prag)
    try:
        conn = sqlite3.connect(db, isolation_level=None)
        P.harden(conn, budget)            # no extension loading, DEFENSIVE, engine limits (P.LIMITS), the progress handler: each only where this python has the API
        for p in pragmas: retry(lambda p=p: conn.execute(p).fetchall(), "open")
        retry(lambda: conn.execute("PRAGMA trusted_schema = OFF").fetchall(), "open")   # whatever the pragma file says
    except sqlite3.OperationalError as e:      # a read-only directory or file, a path that cannot be created: the environment, not a migration
        if any(w in str(e).lower() for w in ("unable to open", "readonly", "read-only")): raise SelfError("migrate: cannot open the database %s for writing: %s" % (db, e))
        raise
    while True:
        # peek (no lock) only to learn which mode the next file needs; the decision is re-made under the lock
        try: peek = {v for (v,) in retry(lambda: conn.execute("SELECT version FROM schema_migrations").fetchall(), "ledger read")}
        except sqlite3.OperationalError: peek = set()
        nxt = next(((v, n) for v, n in fl if v not in peek), None)
        rebuild = nxt is not None and is_rebuild(read_text(os.path.join(mdir, nxt[1])))
        conn.execute("PRAGMA foreign_keys = %s" % ("OFF" if rebuild else "ON"))   # a no-op inside a transaction
        retry(lambda: conn.execute("BEGIN IMMEDIATE"), "write lock")
        try:
            conn.execute(LEDGER)
            applied = read_ledger(conn, fl, mdir)
            todo = next(((v, n) for v, n in fl if v not in applied), None)
            if todo is None: conn.execute("COMMIT"); break
            if is_rebuild(read_text(os.path.join(mdir, todo[1]))) != rebuild:
                conn.execute("ROLLBACK"); continue          # another migrator moved the ledger: redo with the right mode
        except BaseException:
            try: conn.execute("ROLLBACK")
            except sqlite3.Error: pass
            raise
        raw = open(os.path.join(mdir, todo[1]), "rb").read()
        apply_one(conn, todo[0], todo[1], raw, budget)
        print("applied %s" % todo[1])
    conn.execute("PRAGMA foreign_keys = ON")
    bad = conn.execute("PRAGMA foreign_key_check").fetchall()
    if bad:
        print("migrate: foreign_key_check found %d violation(s)" % len(bad), file=sys.stderr); return 1
    ic = [r[0] for r in conn.execute("PRAGMA integrity_check")]
    if ic != ["ok"]:
        print("migrate: integrity_check: %s" % ic[:3], file=sys.stderr); return 1
    print("ok: schema version %d" % len(fl)); return 0


def run_cli(argv):
    """main() with every failure mapped to an exit code: 0 applied, 1 refusal or finding, 2 usage or self-error."""
    try: return main(argv)
    except SelfError as e:
        print(e.code, file=sys.stderr); return 2
    except sqlite3.Error as e:
        print("migrate: database error: %s" % e, file=sys.stderr); return 1
    except (OSError, ValueError, RuntimeError, ImportError, AttributeError, TypeError, LookupError) as e:
        print("migrate: self-error: %s: %s" % (type(e).__name__, e), file=sys.stderr); return 2


if __name__ == "__main__":
    sys.dont_write_bytecode = True
    sys.exit(run_cli(sys.argv[1:]))
