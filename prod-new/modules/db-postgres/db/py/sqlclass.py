"""sqlclass.py - the ONE SQL reader of the database module's migration runner and of its static check.

The runner (migrate.py) and the check (scripts/db-outbox-check.sh) import this file, so what the check
accepts is what the runner executes. Two readers would drift: a migration the check passed and the
runner refused, or the reverse, is the failure this single file prevents.

What it does (pure functions, standard library only, no I/O):
  tokenize(text)        -> tokens [(kind, text, line)], comments dropped. kinds: word, qident, string, dollar,
                           number, punct. Understands -- comments, nested block comments, '' strings, E'..'
                           strings with backslashes, "quoted identifiers" with "" escapes, $tag$ ... $tag$.
  split_statements(tokens) -> [Statement]; a statement ends at a top-level `;` (inside parentheses a `;` is
                           an error the caller sees as an unterminated statement).
  classify(stmt)        -> (kind, refusal): kind is a name from ALLOWED, or None with a human reason. The
                           migration language is an ALLOWLIST of statement kinds and ALTER TABLE actions;
                           everything else is refused (a denylist over SQL loses: ALTER ... SET, DO blocks,
                           COPY ... PROGRAM, SET ROLE, quoted spellings all get past a list of bad words).
  top_clauses(tokens)   -> {CLAUSE: tokens} of a SELECT/UPDATE/DELETE at parenthesis depth 0.
  split_top(tokens, kw) -> the tokens split at depth-0 occurrences of the word `kw` (AND, comma ...).
  norm(tokens)          -> a canonical lower-cased string, for comparing expressions.

It does NOT evaluate SQL, expand functions, or understand search_path; names are compared as written,
lower-cased, quotes removed. A statement it cannot classify is refused, never guessed at.
"""
import re

WORD = re.compile(r"[A-Za-z_\u0080-￿][A-Za-z0-9_$\u0080-￿]*")
NUM = re.compile(r"[0-9]+(?:\.[0-9]*)?(?:[eE][+-]?[0-9]+)?|\.[0-9]+")
DTAG = re.compile(r"\$(?:[A-Za-z_\u0080-￿][A-Za-z0-9_\u0080-￿]*)?\$")


class SqlError(Exception):
    pass


def tokenize(text):
    toks, i, n, line = [], 0, len(text), 1
    while i < n:
        c = text[i]
        if c == "\n":
            line += 1
            i += 1
        elif c in " \t\r\f\v":
            i += 1
        elif text.startswith("--", i):
            j = text.find("\n", i)
            i = n if j < 0 else j
        elif text.startswith("/*", i):
            depth, j, start = 1, i + 2, line
            while j < n and depth:
                if text.startswith("/*", j):
                    depth += 1
                    j += 2
                elif text.startswith("*/", j):
                    depth -= 1
                    j += 2
                else:
                    if text[j] == "\n":
                        line += 1
                    j += 1
            if depth:
                raise SqlError("unterminated block comment (line %d)" % start)
            i = j
        elif c == "'" or (c in "eE" and text.startswith("'", i + 1) and not (i > 0 and (text[i - 1].isalnum() or text[i - 1] in "_$"))):
            esc = c in "eE"
            j, start = i + (2 if esc else 1), line
            while True:
                if j >= n:
                    raise SqlError("unterminated string (line %d)" % start)
                if esc and text[j] == "\\":
                    j += 2
                    continue
                if text[j] == "'":
                    if text.startswith("'", j + 1):
                        j += 2
                        continue
                    j += 1
                    break
                if text[j] == "\n":
                    line += 1
                j += 1
            toks.append(("string", text[i:j], start))
            i = j
        elif c == '"':
            j, start = i + 1, line
            while True:
                if j >= n:
                    raise SqlError("unterminated quoted identifier (line %d)" % start)
                if text[j] == '"':
                    if text.startswith('"', j + 1):
                        j += 2
                        continue
                    j += 1
                    break
                j += 1
            toks.append(("qident", text[i + 1:j - 1].replace('""', '"'), start))
            i = j
        elif c == "$" and DTAG.match(text, i):
            tag = DTAG.match(text, i).group(0)
            j = text.find(tag, i + len(tag))
            if j < 0:
                raise SqlError("unterminated dollar-quoted string %s (line %d)" % (tag, line))
            toks.append(("dollar", text[i:j + len(tag)], line))
            line += text.count("\n", i, j + len(tag))
            i = j + len(tag)
        elif c.isdigit() or (c == "." and i + 1 < n and text[i + 1].isdigit()):
            m = NUM.match(text, i)
            toks.append(("number", m.group(0), line))
            i = m.end()
        elif WORD.match(text, i):
            m = WORD.match(text, i)
            toks.append(("word", m.group(0), line))
            i = m.end()
        else:
            toks.append(("punct", c, line))
            i += 1
    return toks


class Statement:
    def __init__(self, toks):
        self.toks = toks
        self.line = toks[0][2] if toks else 0

    def words(self):
        """Leading words, upper-cased, for classification (a quoted identifier is never a keyword)."""
        return [t[1].upper() if t[0] == "word" else "?" + t[0] for t in self.toks]


def split_statements(toks):
    out, cur, depth = [], [], 0
    for t in toks:
        if t[0] == "punct" and t[1] == "(":
            depth += 1
        elif t[0] == "punct" and t[1] == ")":
            depth -= 1
        if t[0] == "punct" and t[1] == ";" and depth <= 0:
            if cur:
                out.append(Statement(cur))
            cur, depth = [], 0
        else:
            cur.append(t)
    if cur:
        raise SqlError("the last statement (line %d) has no terminating ';'" % cur[0][2])
    return out


TXN = {"BEGIN", "COMMIT", "END", "ROLLBACK", "START", "SAVEPOINT", "RELEASE", "ABORT", "PREPARE"}
# statement kinds a migration may hold; a new kind is a deliberate edit of this table.


def _skip(w, i, *opts):
    """index after any of the optional word-sequences in opts, repeatedly."""
    moved = True
    while moved:
        moved = False
        for o in opts:
            ow = o.split()
            if w[i:i + len(ow)] == ow:
                i += len(ow)
                moved = True
    return i


NO_TX_MARKER = "-- migrate:no-transaction"
TIMEOUTS = ("LOCK_TIMEOUT", "STATEMENT_TIMEOUT", "IDLE_IN_TRANSACTION_SESSION_TIMEOUT")


def migration_mode(text):
    """"no-transaction" when the FIRST line is exactly the marker, else "transaction"."""
    first = text.split("\n", 1)[0].strip()
    return "no-transaction" if first == NO_TX_MARKER else "transaction"


def classify(stmt, no_tx=False):
    """-> (kind, None) when allowed, else (None, reason). no_tx: the file carries the no-transaction marker, so the
    runner executes it OUTSIDE a transaction: only SET <timeout> and CREATE [UNIQUE] INDEX CONCURRENTLY are allowed there."""
    w = stmt.words()
    if no_tx:
        k, why = classify(stmt)
        if k is None and w[:1] == ["CREATE"] and "INDEX" in w[:4] and "CONCURRENTLY" in w[:8]:
            return "CREATE INDEX CONCURRENTLY", None
        if k == "SET timeout":
            return k, None
        return None, why if k is None and w[:1] == ["CREATE"] and "CONCURRENTLY" in w[:8] else "a no-transaction file holds only SET <timeout> and CREATE INDEX CONCURRENTLY (found %s)" % (k or w[:1])
    if not w:
        return None, "empty statement"
    h = w[0]
    if h in TXN:
        return None, "transaction control (%s): the runner wraps every migration in one transaction and records it in the same one" % h
    if h in ("GRANT", "REVOKE"):
        return None, "%s: privileges belong to the bootstrap SQL (roles.sql, outbox-roles.sql), never to a migration" % h
    if h == "CREATE":
        i = _skip(w, 1, "OR REPLACE", "UNIQUE", "TEMP", "TEMPORARY", "UNLOGGED")
        if "CONCURRENTLY" in w[:8]:
            return None, "CREATE ... CONCURRENTLY cannot run inside the transaction the runner wraps around a migration (start the file with `-- migrate:no-transaction` and hold nothing else but SET <timeout> and that one statement)"
        nxt = w[i] if i < len(w) else ""
        if nxt in ("TABLE", "INDEX", "TRIGGER", "VIEW", "SEQUENCE", "TYPE"):
            return "CREATE " + nxt, None
        if nxt == "FUNCTION":
            definer = any(a == "SECURITY" and b == "DEFINER" for a, b in zip(w, w[1:]))
            head = []
            for t in stmt.toks:
                if t[0] == "dollar":
                    break
                head.append(t)
            pinned = "set search_path=pg_catalog" in norm(head)
            if definer and not pinned:
                return None, "CREATE FUNCTION ... SECURITY DEFINER without SET search_path = pg_catalog, pg_temp: a definer function with a writable search_path is a privilege escalation"
            return "CREATE FUNCTION", None
        return None, "CREATE %s is not an allowed migration statement (roles, schemas, databases, extensions are bootstrap work)" % nxt
    if h == "ALTER" and len(w) > 2 and w[1] == "TABLE":
        i = _skip(w, 2, "IF EXISTS", "ONLY") + 1          # past the table name
        if i + 1 < len(stmt.toks) and stmt.toks[i][1] == ".":
            i += 2                                         # schema.table
        act = w[i:]
        if act[:2] == ["ADD", "COLUMN"] or act[:2] == ["ADD", "CONSTRAINT"]:
            return "ALTER TABLE " + " ".join(act[:2]), None
        if act[:1] == ["SET"] and i + 1 < len(stmt.toks) and stmt.toks[i + 1][1] == "(":
            return "ALTER TABLE SET (", None
        if act[:2] == ["ENABLE", "TRIGGER"] or act[:3] == ["ENABLE", "ALWAYS", "TRIGGER"]:
            return "ALTER TABLE ENABLE TRIGGER", None
        if act[:2] == ["ALTER", "COLUMN"] and act[3:5] == ["SET", "DEFAULT"]:
            return "ALTER TABLE ALTER COLUMN SET DEFAULT", None
        return None, "ALTER TABLE action %r is not allowed (add column/constraint, set default, set storage options, enable trigger only)" % " ".join(act[:3])
    if h == "COMMENT":
        return "COMMENT", None
    if h in ("DROP", "TRUNCATE"):
        return None, "%s: forward-only migrations do not destroy; a destructive change is a separate, acknowledged operation" % h
    if h in ("INSERT", "UPDATE", "DELETE", "MERGE", "COPY"):
        return None, "%s: data changes are not schema migrations" % h
    if h == "SET":
        i = 1
        if i < len(w) and w[i] in ("LOCAL", "SESSION"):
            i += 1
        if i < len(w) and w[i] in TIMEOUTS and i + 1 < len(w) and (w[i + 1] == "TO" or stmt.toks[i + 1][1] == "="):
            return "SET timeout", None
        return None, "SET is allowed only for lock_timeout, statement_timeout and idle_in_transaction_session_timeout (not roles, search_path or anything else)"
    if h in ("RESET", "DO", "CALL", "EXECUTE", "LOCK", "VACUUM", "ANALYZE", "CLUSTER", "REINDEX", "REFRESH", "NOTIFY", "LISTEN", "SELECT", "WITH", "ALTER", "SECURITY", "IMPORT"):
        return None, "%s is not an allowed migration statement" % h
    return None, "unrecognised statement starting with %s" % h


def parse_migration(text):
    """-> (statements [(kind, Statement)], problems [(line, reason)]). Never raises on SQL content."""
    try:
        toks = tokenize(text)
    except SqlError as e:
        return [], [(0, str(e))]
    for t in toks:
        if t[0] == "punct" and t[1] == "\\":
            return [], [(t[2], "a backslash outside a string: psql would read it as a meta-command")]
    try:
        stmts = split_statements(toks)
    except SqlError as e:
        return [], [(0, str(e))]
    ok, bad = [], []
    no_tx = migration_mode(text) == "no-transaction"
    for i, t in enumerate(toks[:-1]):
        nx = toks[i + 1]
        if t[0] == "punct" and t[1] == ":" and nx[0] in ("word", "string", "qident") and not (i and toks[i - 1][1] == ":"):
            bad.append((t[2], "a psql variable reference (:name, :'name', :\"name\"): psql would interpolate it; write the value out"))
            break
    for s in stmts:
        k, why = classify(s, no_tx)
        if k is None:
            bad.append((s.line, why))
        else:
            ok.append((k, s))
    if not stmts:
        bad.append((0, "the file holds no statement"))
    if no_tx and not bad and [k for k, _ in ok].count("CREATE INDEX CONCURRENTLY") != 1:
        bad.append((0, "a no-transaction file holds exactly ONE CREATE INDEX CONCURRENTLY (and SET <timeout> lines)"))
    return ok, bad


def concurrent_index_target(ok):
    """(schema, index name) of the one CREATE INDEX CONCURRENTLY of a no-transaction file, or (None, reason).
    The table must be schema-qualified: the index lives in the table's schema."""
    for kind, st in ok:
        if kind != "CREATE INDEX CONCURRENTLY":
            continue
        w = st.words()
        i = w.index("CONCURRENTLY") + 1
        if w[i:i + 3] == ["IF", "NOT", "EXISTS"]:
            i += 3
        name = st.toks[i][1]
        j = w.index("ON", i) + 1
        if w[j] == "ONLY":
            j += 1
        if j + 2 < len(st.toks) and st.toks[j + 1][1] == ".":
            return (st.toks[j][1], name), None
        return None, "schema-qualify the table of a CREATE INDEX CONCURRENTLY (the index is created in the table's schema)"
    return None, "no CREATE INDEX CONCURRENTLY"


# ---- expression / clause helpers (used by the check on the relay's SQL) -------------------------------------
CLAUSES = ("WITH", "SELECT", "FROM", "SET", "WHERE", "RETURNING", "GROUP", "ORDER", "LIMIT", "FOR", "USING")


def top_clauses(toks):
    """Split at depth-0 clause keywords. Key = the keyword (GROUP/ORDER keep their BY). A repeated keyword at
    depth 0 is kept under KEY#2 so a second WHERE cannot hide."""
    out, cur, depth = {}, None, 0
    for t in toks:
        if t[0] == "punct" and t[1] == "(":
            depth += 1
        elif t[0] == "punct" and t[1] == ")":
            depth -= 1
        if depth == 0 and t[0] == "word" and t[1].upper() in CLAUSES:
            k, n = t[1].upper(), 1
            while k in out:
                n += 1
                k = "%s#%d" % (t[1].upper(), n)
            out[k] = []
            cur = k
            continue
        if cur is not None:
            out[cur].append(t)
    return out


def split_top(toks, kw):
    kw = kw.upper()
    parts, cur, depth = [], [], 0
    for t in toks:
        if t[0] == "punct" and t[1] == "(":
            depth += 1
        elif t[0] == "punct" and t[1] == ")":
            depth -= 1
        if depth == 0 and ((kw == "," and t[0] == "punct" and t[1] == ",") or (t[0] == "word" and t[1].upper() == kw)):
            parts.append(cur)
            cur = []
        else:
            cur.append(t)
    parts.append(cur)
    return parts


def norm(toks):
    """canonical text: words lower-cased, quoted identifiers by value, strings kept, single spaces."""
    o = []
    for k, t, _ in toks:
        o.append(t.lower() if k in ("word", "qident") else t)
    s = " ".join(o)
    return re.sub(r"\s*([^\w\s'\"$])\s*", r"\1", s)
