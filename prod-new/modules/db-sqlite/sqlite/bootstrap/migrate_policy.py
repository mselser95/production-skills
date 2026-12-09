"""migrate_policy.py: the lexer, the splitter and the engine guard behind bootstrap/migrate.py (standard library only).

One code path. The runner and the module check both validate a migration file by calling migrate.validate_file / migrate.plan
on the EXACT text the runner will execute (the file's bytes, strictly UTF-8 decoded, no newline translation). Three layers:
  1. file-level text rules (text_problems): BOM, control characters, a lone CR, a character SQLite cannot tokenise, an
     unterminated comment / string / quoted name. Refusing is safe whichever way the engine would have read such text.
  2. a real tokenizer for SQLite's lexical rules (lex) and a splitter that takes every statement boundary from the engine itself
     (sqlite3.complete_statement) and cross-checks the lexer against it (split); the statement-head allowlist lives in migrate.plan.
  3. Guard: an sqlite3 authorizer installed around every statement of a migration file. It sees what the ENGINE will do, so it
     cannot be fooled by a lexing difference: it is the primary control, the tokenizer gives the precise message.
Also here: db_path_problem (what a database path may be), pragma_file_problem (what pragmas.sql may contain)."""
import os, re, sqlite3, time

# ---------------------------------------------------------------- lexer
OPS = set("(),;.+-*/%&|~<>=!")        # every other ASCII punctuation is not an SQLite token outside a string or comment
SUPPRESSIBLE = ("SELECT", "ANALYZE", "REINDEX")
LEDGER_NAMES = {"schema_migrations"}


def _idc(c):
    """An identifier character as SQLite sees it: ASCII letters, digits, `_`, `$`, and every non-ASCII character."""
    return c == "_" or c == "$" or (c.isascii() and c.isalnum()) or ord(c) >= 0x80


def lex(text):
    """-> (tokens, problems). tokens: (kind, text, pos); kind c=comment w=word n=number i=quoted name ("x" `x` [x]) s=string
    v=variable p=one punctuation character b=a character SQLite cannot tokenise. Whitespace is exactly space, \\t, \\n, \\f, \\r.
    An unterminated `/*` runs to the end of the input (SQLite accepts it, so it is reported); an unterminated quote is reported."""
    out, probs, i, n = [], [], 0, len(text)
    while i < n:
        c = text[i]
        if c in " \t\n\f\r": i += 1
        elif text.startswith("--", i):
            j = text.find("\n", i); j = n if j < 0 else j
            out.append(("c", text[i:j], i)); i = j
        elif text.startswith("/*", i):
            j = text.find("*/", i + 2)
            if j < 0: probs.append("line %d: unterminated /* comment: SQLite runs it to the end of the file, so everything after it would silently not execute" % (text.count("\n", 0, i) + 1)); j = n
            else: j += 2
            out.append(("c", text[i:j], i)); i = j
        elif c in "'\"`":
            j = i + 1
            while j < n:
                if text[j] == c:
                    if j + 1 < n and text[j + 1] == c: j += 2; continue
                    break
                j += 1
            if j >= n: probs.append("line %d: unterminated %s" % (text.count("\n", 0, i) + 1, "string literal" if c == "'" else "quoted name")); j = n - 1
            out.append(("s" if c == "'" else "i", text[i:j + 1], i)); i = j + 1
        elif c == "[":
            j = text.find("]", i)
            if j < 0: probs.append("line %d: unterminated [bracket] name" % (text.count("\n", 0, i) + 1)); j = n - 1
            out.append(("i", text[i:j + 1], i)); i = j + 1
        elif c.isascii() and c.isdigit() or (c == "." and i + 1 < n and text[i + 1].isascii() and text[i + 1].isdigit()):
            j = i + 1
            while j < n and (_idc(text[j]) or text[j] == "." or (text[j] in "+-" and text[j - 1] in "eE" and not text[i:j].lower().startswith("0x"))): j += 1
            out.append(("n", text[i:j], i)); i = j
        elif _idc(c) and c != "$":
            j = i
            while j < n and _idc(text[j]): j += 1
            out.append(("w", text[i:j], i)); i = j
        elif c in "?:@$":
            j = i + 1
            while j < n and (_idc(text[j]) or (c != "?" and text[j] == ":")): j += 1
            out.append(("v", text[i:j], i)); i = j
        elif c in OPS: out.append(("p", c, i)); i += 1
        else: out.append(("b", c, i)); i += 1
    return out, probs


def legacy(tok):
    """(kind, text) in the shape the older helpers (dropped_tables, exempt_targets, explain-check) read: kinds w i s p, quotes stripped."""
    k, t, _ = tok
    if k in ("w", "n"): return ("w", t)
    if k == "i": return ("i", t[1:-1].replace(t[0] * 2, t[0]) if t[0] != "[" else t[1:-1])
    if k == "s": return ("s", t[1:-1].replace("''", "'"))
    return ("p", t)


def text_problems(text):
    """File-level rules on the decoded text; each is a problem string `RULE: ...`. Applied before anything is tokenised."""
    probs = []
    if "\ufeff" in text: probs.append("BOM: a byte-order mark (U+FEFF) is whitespace to SQLite but not to a reader: remove it")
    for m in re.finditer(r"[\x00-\x08\x0b\x0e-\x1f\x7f-\x9f\u2028\u2029]", text):
        probs.append("CONTROL: control character U+%04X at line %d (SQLite stops at a NUL and treats the others as part of a name or an error)" % (ord(m.group()), text.count("\n", 0, m.start()) + 1)); break
    if re.search(r"\r(?!\n)", text): probs.append("LONE-CR: a carriage return not followed by a line feed (a `--` comment ends only at LF, so a CR-terminated line would swallow the rest of the file)")
    if probs: return probs
    toks, lp = lex(text)
    probs += ["UNTERMINATED: " + p for p in lp]
    for k, t, pos in toks:
        if k == "b": probs.append("LEXICAL: character %r at line %d is not an SQLite token" % (t, text.count("\n", 0, pos) + 1)); break
    return probs


class Stmt:
    """One statement as the engine splits it: sql (exactly the text executed), toks (legacy 2-tuples, comments dropped), lead (comment
    tokens before the first token: where a `-- policy-allow:` must sit), later (comment tokens after it), line (1-based)."""
    def __init__(self, sql, raw, line, start):
        self.sql, self.line, self.start = sql, line, start
        body = [t for t in raw if t[0] != "c"]
        first = body[0][2] if body else len(sql)
        self.lead = [t for t in raw if t[0] == "c" and t[2] < first]
        self.later = [t for t in raw if t[0] == "c" and t[2] >= first]
        self.toks = [legacy(t) for t in body]
        self.raw = body


def split(text):
    """-> (statements, dangling_comments). Statement boundaries are the engine's own decision (complete_statement at every `;` the
    lexer finds outside strings and comments); a trigger body is therefore one statement. Cross-check: no `;` inside a piece may be a
    boundary for the engine, else the lexer and the engine disagree and the file is refused. Text after the last `;` that holds a
    token is an incomplete statement (ValueError)."""
    toks, _ = lex(text)
    out, start = [], 0
    for k, t, pos in toks:
        if k == "p" and t == ";":
            cand = text[start:pos + 1]
            if sqlite3.complete_statement(cand): out.append((start, pos + 1)); start = pos + 1
    tail = [t for t in toks if t[2] >= start]
    if any(t[0] != "c" for t in tail): raise ValueError("incomplete statement at end of file (every statement must end with `;`)")
    stmts = []
    for a, b in out:
        piece = text[a:b]
        q = piece.find(";")
        while 0 <= q < len(piece) - 1:
            if sqlite3.complete_statement(piece[:q + 1]): raise ValueError("lexer disagreement: the engine ends a statement at line %d where this tokenizer does not" % (text.count("\n", 0, a + q) + 1))
            q = piece.find(";", q + 1)
        raw = [t[:2] + (t[2] - a,) for t in toks if a <= t[2] < b]
        body = [t for t in raw if t[0] != "c"]
        stmts.append(Stmt(piece, raw, text.count("\n", 0, a + (body[0][2] if body else 0)) + 1, a))
    return stmts, [t for t in tail if t[0] == "c"]


# ---------------------------------------------------------------- the engine guard
def _codes(*names): return {getattr(sqlite3, n) for n in names if hasattr(sqlite3, n)}


ALLOW = _codes("SQLITE_CREATE_INDEX", "SQLITE_CREATE_TABLE", "SQLITE_CREATE_TRIGGER", "SQLITE_CREATE_VIEW", "SQLITE_DROP_INDEX",
                "SQLITE_DROP_TABLE", "SQLITE_DROP_TRIGGER", "SQLITE_DROP_VIEW", "SQLITE_ALTER_TABLE", "SQLITE_SELECT", "SQLITE_READ", "SQLITE_RECURSIVE")
WRITES = _codes("SQLITE_INSERT", "SQLITE_UPDATE", "SQLITE_DELETE")
FUNC_ALLOW = frozenset("""abs avg ceil ceiling changes char coalesce concat concat_ws count date datetime floor format glob group_concat hex ifnull iif
instr json json_array json_extract json_object json_type json_valid julianday last_insert_rowid length like likelihood likely lower
ltrim max min nullif octet_length printf quote random randomblob replace round rtrim sign strftime string_agg substr substring sum time
total trim typeof unhex unicode unixepoch unlikely upper zeroblob""".split())
FUNC_INTERNAL = frozenset("sqlite_rename_table sqlite_rename_column sqlite_rename_test sqlite_rename_quotefix sqlite_drop_column".split())
FUNC_DENY = frozenset("load_extension readfile writefile edit fts3_tokenizer zipfile".split())
DDL = ("CREATE", "ALTER", "DROP")
BOOKKEEPING = DDL + ("ANALYZE",)       # heads whose statements legitimately write sqlite_master / sqlite_sequence / sqlite_stat1


class Guard:
    """The authorizer. `head` (CREATE/ALTER/DROP/INSERT/...) and `extra` (action codes one suppression allows) are set per statement by the
    runner. Everything not in ALLOW is denied: TRANSACTION, SAVEPOINT, PRAGMA, ATTACH, DETACH, ANALYZE, REINDEX (except the one a
    CREATE INDEX issues for itself), PRAGMA (except the quick_check an ALTER issues for itself), TEMP objects, virtual tables, and any function outside FUNC_ALLOW. INSERT/UPDATE/DELETE never touch
    the ledger; they touch sqlite_* only for the schema bookkeeping of a CREATE/ALTER/DROP."""
    def __init__(self): self.head, self.extra, self.denied = "", frozenset(), []

    def _no(self, what): self.denied.append(what); return sqlite3.SQLITE_DENY

    def __call__(self, action, a1, a2, db, trig):
        names = _NAMES
        if action in WRITES:
            t = (a1 or "").lower()
            if t in LEDGER_NAMES: return self._no("%s on the migration ledger" % names.get(action, action))
            if t.startswith("sqlite_") and self.head not in BOOKKEEPING: return self._no("%s on %s outside a CREATE/ALTER/DROP/ANALYZE" % (names.get(action, action), a1))
            return sqlite3.SQLITE_OK
        if action == getattr(sqlite3, "SQLITE_FUNCTION", -1):
            f = (a2 or "").lower()
            if f in FUNC_ALLOW or (f in FUNC_INTERNAL and self.head in DDL): return sqlite3.SQLITE_OK
            return self._no("FUNCTION %s is not on the allowlist" % (a2 or "?"))
        if action in ALLOW or action in self.extra:
            if action in (getattr(sqlite3, "SQLITE_DROP_TABLE", -1), getattr(sqlite3, "SQLITE_ALTER_TABLE", -1)) and ((a1 or "").lower() in LEDGER_NAMES or (a2 or "").lower() in LEDGER_NAMES):
                return self._no("%s of the migration ledger" % names.get(action, action))
            return sqlite3.SQLITE_OK
        if action == getattr(sqlite3, "SQLITE_REINDEX", -1) and self.head == "CREATE": return sqlite3.SQLITE_OK
        if action == getattr(sqlite3, "SQLITE_PRAGMA", -1) and self.head == "ALTER" and a1 == "quick_check": return sqlite3.SQLITE_OK   # ALTER ADD COLUMN on a STRICT/CHECK table verifies the rows itself
        return self._no("%s %s" % (names.get(action, "action %s" % action), a1 or ""))


_NAMES = {getattr(sqlite3, n): n[7:] for n in dir(sqlite3) if n.startswith("SQLITE_") and isinstance(getattr(sqlite3, n), int) and n[7:].split("_")[0] in
          ("CREATE", "DROP", "ALTER", "INSERT", "UPDATE", "DELETE", "SELECT", "READ", "PRAGMA", "FUNCTION", "ATTACH", "DETACH", "REINDEX", "ANALYZE", "TRANSACTION", "SAVEPOINT", "RECURSIVE")}
EXTRA_FOR = {"ANALYZE": _codes("SQLITE_ANALYZE"), "REINDEX": _codes("SQLITE_REINDEX"), "SELECT": frozenset()}


# ---------------------------------------------------------------- connection and path rules
def db_path_problem(p):
    """What a database path may be. None = fine."""
    if not p or not p.strip(): return "the database path is empty (SQLite would open a private temporary database and report success)"
    if "\x00" in p: return "the database path holds a NUL byte"
    if p == ":memory:" or p.lower().startswith("file:"): return "the database path %r is a memory database or a URI (mode=, vfs= and cache= would change the engine's behaviour): give a plain file path" % p
    if os.path.lexists(p) and not os.path.isfile(p): return "the database path %r exists and is not a regular file" % p
    if not os.path.isdir(os.path.dirname(os.path.abspath(p))): return "the directory of the database path %r does not exist" % p
    return None


def _num(v):
    try: return int(v)
    except ValueError: return None


PRAGMA_OK = {
    "journal_mode": lambda v: v == "WAL", "synchronous": lambda v: v in ("NORMAL", "FULL"), "foreign_keys": lambda v: v == "ON",
    "busy_timeout": lambda v: _num(v) is not None and 1000 <= _num(v) <= 60000, "temp_store": lambda v: v == "MEMORY",
    "cache_size": lambda v: _num(v) is not None and _num(v) < 0, "mmap_size": lambda v: _num(v) is not None and _num(v) >= 0,
    "wal_autocheckpoint": lambda v: _num(v) is not None and _num(v) > 0, "journal_size_limit": lambda v: _num(v) is not None and _num(v) > 0,
    "trusted_schema": lambda v: v == "OFF", "secure_delete": lambda v: v in ("ON", "FAST", "OFF")}


def pragma_file_problem(line):
    """One non-empty, comment-stripped line of pragmas.sql: only `PRAGMA name = value;` with an allowed name and value."""
    m = re.fullmatch(r"PRAGMA\s+(\w+)\s*=\s*(\S+?);", line)
    if not m: return "%r is not `PRAGMA name = value;` (the pragma file is not a script: ATTACH, writable_schema and every other statement are refused)" % line
    name, val = m.group(1).lower(), m.group(2).upper()
    if name not in PRAGMA_OK: return "PRAGMA %s is not on the allowlist (%s)" % (name, ", ".join(sorted(PRAGMA_OK)))
    if not PRAGMA_OK[name](val): return "PRAGMA %s = %s is not an allowed value" % (name, val)
    return None


# Engine limits on the runner's connection (read back by the selftest: each one must have taken). Name -> value. The defaults of SQLite are far above
# anything a migration needs (a 1 GB string, a 250M-op program): these keep a hostile or runaway statement inside the engine's own refusal.
LIMITS = (("LENGTH", 16 * 1024 * 1024),            # longest string / blob / row: a 900 MB randomblob() or printf('%.*c') is refused ("string or blob too big")
          ("SQL_LENGTH", 4 * 1024 * 1024),         # longest SQL text of one statement
          ("COMPOUND_SELECT", 100),
          ("EXPR_DEPTH", 200),
          ("VDBE_OP", 100000),                     # size of one compiled statement (not how long it runs: that is the wall-clock budget)
          ("FUNCTION_ARG", 32),
          ("LIKE_PATTERN_LENGTH", 10000),
          ("TRIGGER_DEPTH", 100),
          ("WORKER_THREADS", 0),                   # no helper threads: a sorter cannot outlive the budget
          ("ATTACHED", 0))                         # ATTACH is refused three times over; this is the engine's own refusal


class Budget:
    """Wall-clock budget of ONE migration file (monotonic clock), enforced by a progress handler (called every 1000 VM ops; returning 1 interrupts the
    statement with SQLITE_INTERRUPT). `growth_mb` is the allowance of database growth during the file (PRAGMA max_page_count)."""
    DEFAULT_SECONDS, DEFAULT_GROWTH_MB = 60.0, 256

    def __init__(self, seconds=None, growth_mb=None):
        self.seconds = self.DEFAULT_SECONDS if seconds is None else seconds
        self.growth_mb = self.DEFAULT_GROWTH_MB if growth_mb is None else growth_mb
        self.deadline, self.expired = None, False

    def arm(self): self.expired = False; self.deadline = time.monotonic() + self.seconds
    def disarm(self): self.deadline = None

    def __call__(self):
        if self.deadline is not None and time.monotonic() > self.deadline: self.expired = True; return 1
        return 0


def harden(conn, budget=None):
    """Defence in depth on the runner's connection; each call is a no-op where this python or SQLite lacks the API (reported by the return)."""
    done = []
    steps = [("load_extension off", lambda: conn.enable_load_extension(False)),
             ("DEFENSIVE on", lambda: conn.setconfig(sqlite3.SQLITE_DBCONFIG_DEFENSIVE, True))]
    for name, value in LIMITS:
        steps.append(("limit " + name, lambda n=name, v=value: conn.setlimit(getattr(sqlite3, "SQLITE_LIMIT_" + n), v)))
    if budget is not None: steps.append(("progress handler", lambda: conn.set_progress_handler(budget, 1000)))
    for label, fn in steps:
        try: fn(); done.append(label)
        except (AttributeError, sqlite3.Error): pass
    return done
