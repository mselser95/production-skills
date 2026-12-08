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


# The ONLY SECURITY DEFINER functions a migration may create, by schema-qualified name, with the exact search_path each must pin.
# (The insert guard of the outbox reads the key's maximum seq; the writer role has no SELECT on the table.) Anything else is refused.
DEFINER_ALLOWED = {"outbox.guard_insert": ("pg_catalog", "pg_temp")}
# The ONLY function privilege statements a migration may hold, by schema-qualified name and EXACT argument types (an overload is another function):
#   REVOKE {EXECUTE | ALL [PRIVILEGES]} ON FUNCTION <name>(<types>) FROM PUBLIC      for every function below
#   GRANT EXECUTE ON FUNCTION <name>(<types>) TO <role>                               for the key-lock functions and the role beside them
# (a new function is executable by PUBLIC and a schema default privilege cannot take that away; the definer guard's own migration and the
# key-lock functions' ACL migration therefore revoke it explicitly). Nothing else: no other privilege, object, grantee, GRANT OPTION or CASCADE.
FUNCTION_ACL_REVOKE = {"outbox.guard_insert": (), "outbox.lock_key": ("text",), "outbox.try_lock_key": ("text",)}
FUNCTION_ACL_GRANT = {"outbox.lock_key": ("text",), "outbox.try_lock_key": ("text",)}
FUNCTION_ACL_GRANTEES = ("app_outbox_relay",)
# The schemas a non-transactional index build may target: the ones the migrator owns and this module creates tables in.
NO_TX_SCHEMAS = ("app", "outbox")
DURATION = re.compile(r"^[0-9]+(\.[0-9]+)?\s*(us|ms|s|min|h|d)?$")
_CLAUSE_START = {"RETURNS", "LANGUAGE", "WINDOW", "IMMUTABLE", "STABLE", "VOLATILE", "LEAKPROOF", "CALLED", "STRICT", "EXTERNAL", "SECURITY",
                 "PARALLEL", "COST", "ROWS", "SUPPORT", "SET", "TRANSFORM", "AS"}


def function_header(stmt):
    """Structural reading of CREATE [OR REPLACE] FUNCTION name(...) <clauses> AS <body> <clauses>, on word / punctuation tokens only
    (comments are gone, strings and quoted identifiers are never keywords). -> dict(name, definer, sets, body_kind) or None.
    name: lower-cased schema-qualified word names ("schema.name") or None when quoted / unqualified-unreadable;
    sets: the SET clauses, each a list of token texts; body_kind: the kind of the token right after AS."""
    t = stmt.toks
    i = 0
    if t[i][1].upper() != "CREATE":
        return None
    i += 1
    if i + 1 < len(t) and t[i][1].upper() == "OR" and t[i + 1][1].upper() == "REPLACE":
        i += 2
    if i >= len(t) or t[i][1].upper() != "FUNCTION":
        return None
    i += 1
    name = None
    if i + 2 < len(t) and t[i][0] == "word" and t[i + 1][1] == "." and t[i + 2][0] == "word":
        name = (t[i][1] + "." + t[i + 2][1]).lower()
        i += 3
    elif i < len(t) and t[i][0] == "word":
        name = t[i][1].lower()
        i += 1
    else:
        i += 1
        if i < len(t) and t[i][1] == ".":
            i += 2
    if i >= len(t) or t[i][1] != "(":
        return None
    d, p0 = 0, i
    while i < len(t):
        d += (t[i][1] == "(") - (t[i][1] == ")") if t[i][0] == "punct" else 0
        i += 1
        if d == 0:
            break
    nargs = 0 if i - p0 == 2 else 1 + sum(1 for x in t[p0:i] if x[0] == "punct" and x[1] == ",")    # `()` is two tokens
    clauses, cur, definer, body_kind = [], None, False, None
    while i < len(t):
        k, x = t[i][0], t[i][1]
        if k == "word" and x.upper() == "AS":
            if i + 1 < len(t):
                body_kind = t[i + 1][0]
            i += 2
            cur = None
            continue
        if k == "word" and x.upper() in _CLAUSE_START and x.upper() != "AS":
            cur = [x]
            clauses.append(cur)
        elif cur is not None:
            cur.append(x)
        if k == "word" and x.upper() == "SECURITY" and i + 1 < len(t) and t[i + 1][0] == "word" and t[i + 1][1].upper() == "DEFINER":
            definer = True
        i += 1
    sets = [c for c in clauses if c[0].upper() == "SET"]
    return {"name": name, "definer": definer, "sets": sets, "body_kind": body_kind, "nargs": nargs}


def definer_refusal(hdr):
    """None when the header is an allowed SECURITY DEFINER function, else the reason."""
    want = DEFINER_ALLOWED.get(hdr["name"])
    if want is None:
        return "SECURITY DEFINER is allowed only for %s (this one is %s): a definer function is a privilege boundary, not a migration convenience" % (", ".join(sorted(DEFINER_ALLOWED)), hdr["name"] or "an unreadable name")
    if hdr["nargs"] != 0:
        return "%s must be declared with no arguments: an overload (%d argument(s)) is a different function and is not allowlisted" % (hdr["name"], hdr["nargs"])
    exp = ["SET", "search_path", "=", want[0], ",", want[1]]
    if len(hdr["sets"]) != 1 or [x.lower() if i != 0 else x.upper() for i, x in enumerate(hdr["sets"][0])] != [e.lower() if i else e for i, e in enumerate(exp)]:
        return "%s must carry exactly one `SET search_path = %s, %s` (found %s)" % (hdr["name"], want[0], want[1], hdr["sets"])
    return None


def parse_concurrent_index(stmt):
    """The exact grammar of a no-transaction index build, token by token:
       CREATE [UNIQUE] INDEX CONCURRENTLY IF NOT EXISTS <name> ON [ONLY] <schema>.<table> [USING <method>] ( ... ) [INCLUDE|WITH ( ... )]* [WHERE ...]
    -> ((schema, name), None) or (None, reason). Names are unquoted words (a quoted name is refused: its case would have to round-trip
    through the catalog lookup); IF NOT EXISTS and a name are REQUIRED; the schema is one of NO_TX_SCHEMAS."""
    t = stmt.toks
    wd = lambda j: j < len(t) and t[j][0] == "word"  # noqa: E731
    up = lambda j: t[j][1].upper() if wd(j) else ""  # noqa: E731
    i = 0
    if up(i) != "CREATE":
        return None, "not a CREATE statement"
    i += 1
    if up(i) == "UNIQUE":
        i += 1
    if up(i) != "INDEX" or up(i + 1) != "CONCURRENTLY":
        return None, "not CREATE [UNIQUE] INDEX CONCURRENTLY"
    i += 2
    if [up(i), up(i + 1), up(i + 2)] != ["IF", "NOT", "EXISTS"]:
        return None, "a non-transactional index build needs IF NOT EXISTS (a crash after the build must not leave the file unrunnable)"
    i += 3
    if not wd(i) or up(i) == "ON":
        return None, "a non-transactional index build needs an unquoted index NAME (an unnamed build would add a new duplicate index on every run)"
    name = t[i][1].lower()
    i += 1
    if up(i) != "ON":
        return None, "expected ON after the index name"
    i += 1
    if up(i) == "ONLY":
        i += 1
    if not (wd(i) and i + 2 < len(t) and t[i + 1][1] == "." and wd(i + 2)):
        return None, "the table must be written schema.table with unquoted names"
    schema = t[i][1].lower()
    if schema not in NO_TX_SCHEMAS:
        return None, "the index build targets schema %s; only %s may be built without a transaction" % (schema, ", ".join(NO_TX_SCHEMAS))
    return (schema, name), None


def parse_timeout_set(stmt):
    """SET [LOCAL|SESSION] <timeout> (=|TO) <duration> -> (name, None) or (None, reason); the value must be a duration literal."""
    t = stmt.toks
    i = 1
    if t[0][1].upper() != "SET":
        return None, "not SET"
    if i < len(t) and t[i][1].upper() in ("LOCAL", "SESSION"):
        i += 1
    if not (i < len(t) and t[i][0] == "word" and t[i][1].upper() in TIMEOUTS):
        return None, "SET is allowed only for lock_timeout, statement_timeout and idle_in_transaction_session_timeout (not roles, search_path or anything else)"
    name = t[i][1].lower()
    i += 1
    if not (i < len(t) and (t[i][1] == "=" or (t[i][0] == "word" and t[i][1].upper() == "TO"))):
        return None, "SET %s needs = or TO and a duration" % name
    val = t[i + 1:]
    txt = None
    if len(val) == 1 and val[0][0] in ("string", "number"):
        txt = val[0][1][1:-1] if val[0][0] == "string" else val[0][1]
    elif len(val) == 2 and val[0][0] == "number" and val[1][0] == "word":
        txt = val[0][1] + val[1][1]
    if txt is None or not DURATION.match(txt.strip()):
        return None, "the value of SET %s must be a duration (digits and an optional us|ms|s|min|h|d unit), found %r" % (name, " ".join(x[1] for x in val))
    return name, None


def classify_no_tx(stmt):
    """A statement of a `-- migrate:no-transaction` file: SET lock_timeout / statement_timeout with a duration, or the exact index grammar.
    Nothing is rescued from the ordinary classifier: this function alone decides."""
    t = stmt.toks
    h = t[0][1].upper() if t and t[0][0] == "word" else ""
    if h == "SET":
        name, why = parse_timeout_set(stmt)
        if name is None:
            return None, why
        if name == "idle_in_transaction_session_timeout":
            return None, "a no-transaction file may set only lock_timeout and statement_timeout"
        return "SET timeout", None
    if h == "CREATE":
        tgt, why = parse_concurrent_index(stmt)
        return ("CREATE INDEX CONCURRENTLY", None) if tgt else (None, why)
    return None, "a no-transaction file holds only SET lock_timeout / statement_timeout and one CREATE INDEX CONCURRENTLY IF NOT EXISTS (found %s)" % (h or t[0][1] if t else "nothing")


def parse_function_acl(stmt):
    """REVOKE|GRANT <privilege> ON FUNCTION <schema>.<name>(<type>[, <type>]*) FROM PUBLIC | TO <role>, token by token, nothing after the last token
    allowed. -> (verb, privilege, "schema.name", (types...), grantee) or None when the statement is not of exactly this shape. No substring tests:
    every position is a word or punctuation token compared whole (a quoted identifier is never a keyword)."""
    t = stmt.toks
    wd = lambda j: j < len(t) and t[j][0] == "word"  # noqa: E731
    up = lambda j: t[j][1].upper() if wd(j) else ""  # noqa: E731
    pu = lambda j, c: j < len(t) and t[j][0] == "punct" and t[j][1] == c  # noqa: E731
    verb = up(0)
    if verb not in ("REVOKE", "GRANT"):
        return None
    i, priv = 1, up(1)
    if priv == "ALL":
        priv, i = "ALL", 2
        if up(2) == "PRIVILEGES":
            i = 3
    elif priv == "EXECUTE":
        i = 2
    else:
        return None
    if [up(i), up(i + 1)] != ["ON", "FUNCTION"] or not (wd(i + 2) and pu(i + 3, ".") and wd(i + 4) and pu(i + 5, "(")):
        return None
    name = (t[i + 2][1] + "." + t[i + 4][1]).lower()
    i += 6
    types = []
    while not pu(i, ")"):
        if not wd(i):
            return None
        if wd(i + 1):                    # `name type`: a named argument; the name is not part of the function's identity
            i += 1
        types.append(t[i][1].lower())
        i += 1
        if pu(i, ","):
            i += 1
            if pu(i, ")"):
                return None
    i += 1
    if verb == "REVOKE":
        ok = up(i) == "FROM" and up(i + 1) == "PUBLIC" and i + 2 == len(t)
        who = "PUBLIC"
    else:
        ok = up(i) == "TO" and i + 2 == len(t) and priv == "EXECUTE" and i + 1 < len(t) and t[i + 1][0] in ("word", "qident")
        # an unquoted role folds to lower case; a QUOTED one keeps its case, so only the exact spelling of an allowlisted role counts
        who = (t[i + 1][1].lower() if t[i + 1][0] == "word" else t[i + 1][1]) if ok else ""
    return (verb, priv, name, tuple(types), who) if ok else None


def classify_function_acl(stmt):
    """-> (kind, None) for an allowlisted function privilege statement, else (None, reason)"""
    a = parse_function_acl(stmt)
    if a is not None:
        verb, priv, name, types, who = a
        if verb == "REVOKE" and FUNCTION_ACL_REVOKE.get(name) == types:
            return ("REVOKE EXECUTE (definer)" if name in DEFINER_ALLOWED else "REVOKE EXECUTE (lock function)"), None
        if verb == "GRANT" and FUNCTION_ACL_GRANT.get(name) == types and who in FUNCTION_ACL_GRANTEES:
            return "GRANT EXECUTE (lock function)", None
    return None, ("%s: only `REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC` and `GRANT EXECUTE ON FUNCTION %s TO %s` are allowed in a migration (exact function, exact argument "
                  "types, exact role); other privileges belong to the bootstrap SQL (roles.sql, outbox-roles.sql)"
                  % (stmt.words()[0], "|".join("%s(%s)" % (n, ", ".join(a)) for n, a in sorted(FUNCTION_ACL_REVOKE.items())),
                     "|".join("%s(%s)" % (n, ", ".join(a)) for n, a in sorted(FUNCTION_ACL_GRANT.items())), "|".join(FUNCTION_ACL_GRANTEES)))


def classify(stmt, no_tx=False):
    """-> (kind, None) when allowed, else (None, reason). no_tx: the file carries the no-transaction marker, so the
    runner executes it OUTSIDE a transaction: only SET <timeout> and CREATE [UNIQUE] INDEX CONCURRENTLY are allowed there."""
    w = stmt.words()
    if no_tx:
        return classify_no_tx(stmt)
    if not w:
        return None, "empty statement"
    h = w[0]
    if h in TXN:
        return None, "transaction control (%s): the runner wraps every migration in one transaction and records it in the same one" % h
    if h in ("REVOKE", "GRANT"):
        return classify_function_acl(stmt)
    if h == "CREATE":
        i = _skip(w, 1, "OR REPLACE", "UNIQUE", "TEMP", "TEMPORARY", "UNLOGGED")
        if "CONCURRENTLY" in w[:8]:
            return None, "CREATE ... CONCURRENTLY cannot run inside the transaction the runner wraps around a migration (start the file with `-- migrate:no-transaction` and hold nothing else but SET <timeout> and that one statement)"
        nxt = w[i] if i < len(w) else ""
        if nxt in ("TABLE", "INDEX", "TRIGGER", "VIEW", "SEQUENCE", "TYPE"):
            return "CREATE " + nxt, None
        if nxt == "FUNCTION":
            hdr = function_header(stmt)
            if hdr is None:
                return None, "cannot read this CREATE FUNCTION header"
            if hdr["body_kind"] != "dollar":
                return None, "a function body must be dollar-quoted ($$ ... $$): found %s" % (hdr["body_kind"] or "no AS clause")
            if hdr["definer"]:
                why = definer_refusal(hdr)
                if why:
                    return None, why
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
        name, why = parse_timeout_set(stmt)
        return ("SET timeout", None) if name else (None, why)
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
    br = 0
    for i, t in enumerate(toks[:-1]):
        nx = toks[i + 1]
        if t[0] == "punct" and t[1] in "[]":
            br += 1 if t[1] == "[" else -1
        if (t[0] == "punct" and t[1] == ":" and br <= 0 and nx[0] in ("word", "string", "qident")
                and not (i and toks[i - 1][1] == ":") and not (nx[0] == "punct")):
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
    """(schema, index name) of the one CREATE INDEX CONCURRENTLY of a no-transaction file, from the SAME exact-grammar parse the
    classifier used, or (None, reason)."""
    for kind, st in ok:
        if kind == "CREATE INDEX CONCURRENTLY":
            return parse_concurrent_index(st)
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
