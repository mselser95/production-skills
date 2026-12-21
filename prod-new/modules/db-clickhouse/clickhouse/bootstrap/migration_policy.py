#!/usr/bin/env python3
"""migration_policy.py - the ONE classifier for a migrations directory. Two callers, one verdict:
  * scripts/clickhouse-check.sh imports verdict() (the hermetic check);
  * the compose `policy` service (a python image: the pinned ClickHouse image has none) runs `python3 -I -B migration_policy.py --verdict DIR VERDICT_FILE`:
    it takes an exclusive flock on VERDICT_FILE.lock for the WHOLE classify-and-write (a second concurrent run waits, then writes the same bytes for the same files; past the wait it
    refuses, exit 2, naming the lock), classifies DIR, removes any earlier verdict unless every file is accepted and, ONLY when every file is accepted, writes VERDICT_FILE atomically: line 1 is `<sha256 of THIS file>  migration_policy.py`,
    then one `<sha256>  <name>` line per migration, hashed from the exact bytes that were classified. clickhouse/bootstrap/migrate.sh (the runner) opens no session
    unless that verdict exists, names the policy file it has mounted and matches every file it is about to apply.
Allowlist over the PARSED statement (a token stream: whitespace, comments and line breaks never matter). Usage:
  migration_policy.py DIR                      exit 0 / 1 / 2, one 'REFUSE: statements: <why> [<rule>]' line per finding on stderr; writes nothing
  migration_policy.py --verdict DIR VERDICT    the same, and on exit 0 only, the verdict file; exit 1 findings, exit 2 the policy could not judge
"""
import fcntl, hashlib, os, re, sys, tempfile, time

APP_DB = "app"  # the ONE application database: migrate.sh runs the migrator with `clickhouse-client -d app` (the check compares), every table reference must be APP_DB.<name>
MIN_TTL_DAYS = 30  # equals `schema ttl_min_days` in conf/settings.table (the check compares them)
WORD = re.compile(r"@@?[A-Za-z0-9_.$]+|[A-Za-z_$][A-Za-z0-9_$]*|\d+(?:\.\d+)?")
HEREDOC = re.compile(r"\$([A-Za-z0-9_]*)\$")
WS = " \t\n\f\v"   # ASCII only: whether the server also treats U+00A0 and friends as whitespace is NOT proven, so they are refused (P-LEX)


def lex(text):
    """A hand-written scanner that follows the server's lexer, src/Parsers/Lexer.cpp at tag v26.8.45.6-lts (the tag image.lock pins), read in full for
    these rules (the README lists them): `--` starts a line comment, no space needed, and ends at `\n` ONLY; `/* */` NESTS and an unclosed one is an
    error; `#`, `#!` and `//` are NOT treated as comments: outside a literal they are refused (P-LEX), because treating text as a comment is only safe
    if exactly right and nobody confirmed them on a server, while refusing is safe however the server lexes; so every `\r` outside a string or
    identifier literal is refused too; '...' is a string, "..." and `...` are QUOTED IDENTIFIERS (backslash escapes the next byte,
    a doubled quote is the quote), an unclosed one is an error; $tag$...$tag$ is a heredoc string when the tag is empty or ASCII word characters and a
    closing $tag$ exists (searched anywhere after it), otherwise `$` joins bare words, whose characters are [A-Za-z0-9_$]; whitespace is the ASCII set
    below, and every other non-ASCII byte outside a literal or comment is refused (the server skips Unicode whitespace and starts a string at U+2018
    and an identifier at U+201C: the policy refuses them instead of mirroring them). Returns (statements, problems): problems are P-LEX findings."""
    out, cur, errs, i, n = [], [], [], 0, len(text)
    while i < n:
        c = text[i]
        if c in WS: i += 1; continue
        if text.startswith("--", i):
            k = text.find("\n", i); k = n if k < 0 else k
            if "\r" in text[i:k]: errs.append("P-LEX: a carriage return inside a line comment (the server ends a comment at \\n only; CR is refused outside literals)")
            i = k; continue
        if text.startswith("/*", i):
            depth, k = 1, i + 2
            while k < n and depth:
                if text.startswith("/*", k): depth += 1; k += 2
                elif text.startswith("*/", k): depth -= 1; k += 2
                else: k += 1
            if depth: errs.append("P-LEX: an unterminated /* comment (the server refuses it)"); return out + ([cur] if cur else []), errs
            if "\r" in text[i:k]: errs.append("P-LEX: a carriage return inside a block comment (CR is refused outside literals)")
            i = k; continue
        if c in "'\"`":
            k = i + 1
            while k < n:
                if text[k] == "\\": k += 2; continue
                if text[k] == c:
                    if text[k + 1:k + 2] == c: k += 2; continue
                    break
                k += 1
            if k >= n: errs.append("P-LEX: an unterminated %s literal (the server refuses it)" % c); return out + ([cur] if cur else []), errs
            if c != "'" and "\\" in text[i:k + 1]: errs.append("P-LEX: a backslash inside a quoted identifier is refused (the server decodes escape sequences such as \\x73 there; the policy does not guess)")
            cur.append(("s" if c == "'" else "b", text[i:k + 1])); i = k + 1; continue
        if c == "$":
            hm = HEREDOC.match(text, i)
            if hm:
                close = text.find(hm.group(0), hm.end())
                if close >= 0: cur.append(("s", text[i:close + len(hm.group(0))])); i = close + len(hm.group(0)); continue
        wm = WORD.match(text, i)
        if wm: cur.append(("w", wm.group(0))); i = wm.end(); continue
        if c == ";":
            if cur: out.append(cur)
            cur = []; i += 1; continue
        if c == "#": errs.append("P-LEX: '#' outside a literal is refused (the server reads '# ' and '#!' as comments and any other '#' as an error: a migration needs only -- and /* */)")
        elif c == "/" and text[i + 1:i + 2] == "/": errs.append("P-LEX: '//' outside a literal is refused (the pinned lexer reads it as a line comment, which could not be confirmed on a server: a migration needs only -- and /* */)")
        elif c == "\r": errs.append("P-LEX: a carriage return outside a literal (the server ends a line comment at \\n only: CR line endings are refused, use LF)")
        elif not (32 <= ord(c) < 127): errs.append("P-LEX: character U+%04X outside printable ASCII outside a literal or comment (BOM, no-break space, control: not proven to be whitespace to the server)" % ord(c))
        cur.append(("p", c)); i += 1
    if cur: out.append(cur)
    return out, errs


def tokenize(text): return lex(text)[0]


def U(t): return t[1].upper() if t[0] == "w" else t[1]


def unq(t):
    """the value of a quoted token, exactly as the server reads it: a backslash takes the next byte, a doubled quote is the quote"""
    if t[0] in "sb":
        q, body, out, i = t[1][0], t[1][1:-1], [], 0
        while i < len(body):
            if body[i] == "\\" and i + 1 < len(body): out.append(body[i + 1]); i += 2
            elif body[i] == q and body[i + 1:i + 2] == q: out.append(q); i += 2
            else: out.append(body[i]); i += 1
        return "".join(out)
    return t[1]


def words(st): return [U(t) for t in st]


KW = {"BY", "AS", "IN", "ON", "FROM", "JOIN", "WHERE", "AND", "OR", "NOT", "SELECT", "TYPE", "TTL", "INTERVAL", "SETTINGS", "ORDER", "GROUP", "PRIMARY", "KEY", "PARTITION", "PROJECTION", "INDEX", "ADD", "COLUMN", "COMMENT", "DEFAULT", "MATERIALIZED", "ALIAS", "EPHEMERAL", "THEN", "ELSE", "WHEN", "CASE", "END", "EXISTS", "TABLE", "VIEW", "TO", "GRANULARITY", "DELETE", "WITH", "LIMIT", "BETWEEN", "IF", "IS", "NULL", "ASC", "DESC", "DISTINCT", "MATERIALIZE", "ENGINE", "CODEC", "AFTER", "FIRST", "USING"}
# pure, deterministic, side-effect-free functions (types, aggregates, time, string, number, hash) and the structural names that take parens
FUNC_OK = {w.lower() for w in """
nullable lowcardinality decimal datetime datetime64 fixedstring enum8 enum16 array tuple
bloom_filter minmax set tokenbf_v1 ngrambf_v1 zstd lz4 lz4hc delta doubledelta t64 gorilla
sum count min max avg uniq uniqexact uniqcombined any anylast anyheavy argmin argmax sumstate countstate
todate todatetime todatetime64 todecimal32 todecimal64 touint8 touint16 touint32 touint64 toint8 toint16 toint32 toint64 tofloat32 tofloat64 tostring
tostartofhour tostartofday tostartofminute tostartofmonth tostartofweek toyyyymm toyyyymmdd tohour todayofweek tounixtimestamp now today
lower upper length concat coalesce ifnull if multiif abs round floor ceil intdiv modulo cityhash64 inthash64 inthash32 sipHash64 empty notempty
""".split()}


def expr_problems(st, W, mvhead):
    """No subquery, no table function, no dictionary/lookup function, no unknown call: every NAME followed by '(' (whitespace and line
    breaks between them do not matter, the tokens are already stripped of them) must be an allowlisted pure function or a structural word."""
    out = []
    for k in range(len(st) - 1):
        if st[k][0] in "wb" and st[k + 1] == ("p", "(") and not (k and (st[k - 1] == ("p", ".") or W[k - 1] in ("PROJECTION", "INDEX", "EXISTS"))) and U(st[k]) not in KW and unq(st[k]).lower() not in FUNC_OK and not re.fullmatch(r"(?i)(summing|aggregating|replacing)?mergetree", unq(st[k])):
            out.append("%s(...) is not an allowlisted pure function (no table function, dictionary lookup or unknown call)" % unq(st[k]))
    for k, w in enumerate(W):
        if st[k][0] == "w" and w == "SELECT":
            projx = k >= 3 and W[k - 1] == "(" and (W[k - 3] == "PROJECTION" or (k >= 6 and W[k - 3:k - 1][:1] == ["EXISTS"] and W[k - 6] == "PROJECTION"))
            if not (projx or (mvhead and W[k - 1] == "AS")): out.append("a SELECT is allowed only as the body of a materialized view or of a PROJECTION (no subquery in a DEFAULT, an index or a TTL)")
    return out


def dot_problems(st, W):
    """token indices of every `.` that is not (a) the dot of the object name, (b) the dot of a materialized view's TO target or (c) the dot of a FROM / JOIN
    source: those three are the only places a database can be named, and each is checked to be exactly APP_DB.<name> where it is parsed"""
    ok, j = set(), 0
    if W[:1] == ["CREATE"]:
        j = 2 if W[1:2] != ["MATERIALIZED"] else 3
        if W[j:j + 3] == ["IF", "NOT", "EXISTS"]: j += 3
    elif W[:2] == ["ALTER", "TABLE"]: j = 2
    ok.add(j + 1)
    if W[:2] == ["CREATE", "MATERIALIZED"]: ok.add(j + 5)
    ok |= {k + 2 for k, w in enumerate(W) if st[k][0] == "w" and w in ("FROM", "JOIN")}
    return [i for i, t in enumerate(st) if t == ("p", ".") and i not in ok]


def classify(files, min_ttl=MIN_TTL_DAYS):
    """The verdict. Any exception inside the classifier is a refusal (P-INTERNAL), never a crash and never a pass."""
    try: return _classify(files, min_ttl)
    except Exception as e:  # noqa: BLE001 - fail closed on anything, name it
        return [("MIGRATION", "P-INTERNAL: the classifier failed on this input (%s: %s); refused" % (type(e).__name__, e))], {"tables": {}, "orderby": {}, "projections": {}, "skip_idx": set(), "guard_of": {}, "mig_txt": {}, "statements": {}}


def _classify(files, min_ttl=MIN_TTL_DAYS):
    """files: {name: text}. Returns (errors [(rule, message)], facts {tables, orderby, projections, skip_idx, guard_of})."""
    errs = []
    def fail(rule, msg): errs.append((rule, msg))
    migs = sorted(f for f in files if f.endswith(".sql")); mig_txt = {}; nstmts = {}
    FORBID = {"GRANT", "REVOKE", "DROP", "TRUNCATE", "DETACH", "ATTACH", "SYSTEM", "KILL", "BEGIN", "COMMIT", "ROLLBACK", "USE", "SET", "DATABASE", "RENAME", "EXCHANGE", "OPTIMIZE"}
    FAMILY = {"MERGETREE", "SUMMINGMERGETREE", "AGGREGATINGMERGETREE", "REPLACINGMERGETREE"}
    MONEY = re.compile(r"(?i)(amount|price|total|cost|balance|fee|revenue)")
    tables, orderby, projections, skip_idx = {}, {}, {}, set()
    ALTER_OK = {("ADD", "COLUMN"), ("ADD", "INDEX"), ("ADD", "PROJECTION"), ("MATERIALIZE", "INDEX"), ("MATERIALIZE", "PROJECTION"), ("COMMENT", "COLUMN")}
    ALTER_DESTRUCTIVE = {("MODIFY", "TTL"), ("MODIFY", "COLUMN"), ("DROP", "PARTITION")}
    ENGINE_SETTINGS = {"ttl_only_drop_parts", "index_granularity"}
    COL_TYPES = {"UINT8", "UINT16", "UINT32", "UINT64", "INT8", "INT16", "INT32", "INT64", "DECIMAL", "STRING", "LOWCARDINALITY", "NULLABLE", "DATETIME", "DATETIME64", "DATE", "DATE32", "FIXEDSTRING", "ENUM8", "ENUM16", "FLOAT32", "FLOAT64", "BOOL", "UUID"}
    SKIP_TYPES = {"BLOOM_FILTER", "MINMAX", "SET", "TOKENBF_V1", "NGRAMBF_V1"}
    ORDER_PREFIX = {"events": ["tenant_id", "event_type", "event_time"], "events_hourly": ["tenant_id", "event_type", "hour"]}
    UNIT_DAYS = {"DAY": 1, "WEEK": 7, "MONTH": 30, "YEAR": 365}
    MIN_TTL = min_ttl
    CLAUSES = {"ENGINE", "PARTITION", "ORDER", "PRIMARY", "TTL", "SETTINGS", "COMMENT", "SAMPLE", "AS"}
    def mparen(st, i):
        d = 0
        for k in range(i, len(st)):
            if st[k] == ("p", "("): d += 1
            elif st[k] == ("p", ")"):
                d -= 1
                if d == 0: return k
        return None
    def dsplit(toks):
        out, cur, d = [], [], 0
        for t in toks:
            if t == ("p", "("): d += 1
            elif t == ("p", ")"): d -= 1
            if t == ("p", ",") and d == 0: out.append(cur); cur = []
            else: cur.append(t)
        if cur: out.append(cur)
        return out
    def ids(toks):
        """a comma list of plain identifiers (optionally in one pair of parens); None when anything else is in it"""
        if toks and toks[0] == ("p", "(") and toks[-1] == ("p", ")"): toks = toks[1:-1]
        out = []
        for el in dsplit(toks):
            if len(el) != 1 or el[0][0] not in "wb": return None
            out.append(unq(el[0]).lower())
        return out
    BAD_COLUMN = {"TTL", "EPHEMERAL", "PRIMARY", "SETTINGS", "STATISTICS", "FORMAT", "INTO", "OUTFILE", "CLUSTER"}
    BAD_TRAIL = {"FORMAT", "SETTINGS", "INTO", "OUTFILE", "CLUSTER"}
    FLOATS = {"FLOAT32", "FLOAT64", "BFLOAT16"}
    def top_words(toks):
        """the words of toks that sit at parenthesis depth 0"""
        d, out = 0, []
        for t in toks:
            if t == ("p", "("): d += 1
            elif t == ("p", ")"): d -= 1
            elif d == 0 and t[0] == "w": out.append(U(t))
        return out
    EXPR_DENY = {"IN", "GLOBAL", "SELECT", "FROM", "JOIN", "WITH", "UNION", "INTERSECT", "EXCEPT", "WHERE", "EXISTS", "SETTINGS", "FORMAT", "INTO", "OUTFILE", "ON", "USING", "PREWHERE", "GROUP", "ORDER", "HAVING", "LIMIT", "OFFSET", "ARRAY", "ANY", "ALL"}
    EXPR_PUNCT = set("(),+-*/%=<>!|")
    def expr_ok(f, toks, what):
        """what a column / index expression may contain: numbers, string literals, identifiers that are not followed or preceded by a dot, the
        words of operators and CASE, allowlisted function calls (expr_problems), and the punctuation ( ) , + - * / % = < > ! |. Never IN or any
        word that opens a subquery or a table reference, never a dot (a qualified name reaches another table, system.* or a dictionary), never
        `:`, `[`, `{`, `@` or `?`. P-EXPR."""
        if not toks: fail("SCHEMA", "%s: P-EXPR: %s has an empty expression" % (f, what)); return False
        for t in toks:
            if t[0] == "p" and t[1] not in EXPR_PUNCT: fail("SCHEMA", "%s: P-EXPR: %s expression contains %r (only %s, literals, identifiers and allowlisted functions)" % (f, what, t[1], "".join(sorted(EXPR_PUNCT)))); return False
            if t[0] == "w" and (U(t) in EXPR_DENY or t[1].startswith("@")): fail("SCHEMA", "%s: P-EXPR: %s expression contains the word %s (no IN, subquery, table reference or setting variable)" % (f, what, t[1])); return False
        return True
    def clause_parts(rest, kws):
        """rest split at its depth-0 clause keywords -> ([(KEYWORD, tokens)], garbage_before_first_keyword)"""
        d, parts, junk = 0, [], []
        for t in rest:
            if t == ("p", "("): d += 1
            elif t == ("p", ")"): d -= 1
            if d == 0 and t[0] == "w" and U(t) in kws: parts.append((U(t), [])); continue
            (parts[-1][1] if parts else junk).append(t)
        return parts, junk
    def coldef(f, el, k, alter=False):
        """one column definition (CREATE element or ALTER ADD COLUMN) whose NAME is el[k]: the type head is on the allowlist (the same list for
        both entry points), no Float for a money-like name, and no column-level TTL / EPHEMERAL / PRIMARY KEY / SETTINGS (a column TTL
        silently resets a column to its default after the interval: a delete the TTL rule on the table never sees). Returns the type word."""
        if len(el) < k + 2 or el[k][0] not in "wb" or el[k + 1][0] != "w" or U(el[k + 1]) not in COL_TYPES:
            fail("SCHEMA", "%s: column %s has a type outside the allowlist" % (f, el[k][1] if len(el) > k else "?")); return None
        end = k + 2
        if len(el) > k + 2 and el[k + 2] == ("p", "("):
            e2 = mparen(el, k + 2)
            if e2 is None: fail("SCHEMA", "%s: column %s has unbalanced parentheses in its type" % (f, el[k][1])); return None
            end = e2 + 1
        if MONEY.search(el[k][1]):
            fl = [t[1] for t in el[k + 1:end] if t[0] == "w" and U(t) in FLOATS]
            if fl: fail("SCHEMA", "%s: money-like column %s must be Decimal, not %s" % (f, el[k][1], fl[0]))
        bad = BAD_COLUMN & set(top_words(el[end:]))
        if bad: fail("SCHEMA", "%s: P-COLUMN-CLAUSE: column %s uses %s (a column TTL deletes data by itself, PRIMARY KEY/EPHEMERAL/SETTINGS change the layout: none of them belongs in a migration)" % (f, el[k][1], sorted(bad)))
        if bad: return U(el[k + 1])
        # the tail is a CLOSED WORLD: DEFAULT|MATERIALIZED|ALIAS expr, COMMENT 'x', CODEC(...), and in an ALTER AFTER col | FIRST; each once
        parts, junk = clause_parts(el[end:], {"DEFAULT", "MATERIALIZED", "ALIAS", "COMMENT", "CODEC"} | ({"AFTER", "FIRST"} if alter else set()))
        if junk: fail("SCHEMA", "%s: P-COLUMN-TAIL: column %s: %s after the type is not a clause the policy knows (DEFAULT, MATERIALIZED, ALIAS, COMMENT, CODEC%s)" % (f, el[k][1], " ".join(t[1] for t in junk[:4]), ", AFTER, FIRST" if alter else ""))
        seen = [kw for kw, _ in parts]
        if len(seen) != len(set(seen)) or len({"DEFAULT", "MATERIALIZED", "ALIAS"} & set(seen)) > 1: fail("SCHEMA", "%s: P-COLUMN-TAIL: column %s repeats a clause or sets more than one of DEFAULT / MATERIALIZED / ALIAS" % (f, el[k][1]))
        for kw, body in parts:
            if kw in ("DEFAULT", "MATERIALIZED", "ALIAS"): expr_ok(f, body, "column " + el[k][1] + " " + kw)
            elif kw == "COMMENT" and not (len(body) == 1 and body[0][0] == "s"): fail("SCHEMA", "%s: P-COLUMN-TAIL: COMMENT takes exactly one string" % f)
            elif kw == "CODEC" and not (len(body) >= 3 and body[0] == ("p", "(") and mparen(body, 0) == len(body) - 1): fail("SCHEMA", "%s: P-COLUMN-TAIL: CODEC takes one parenthesised list" % f)
            elif kw == "AFTER" and not (len(body) == 1 and body[0][0] in "wb"): fail("SCHEMA", "%s: P-COLUMN-TAIL: AFTER takes one column name" % f)
            elif kw == "FIRST" and body: fail("SCHEMA", "%s: P-COLUMN-TAIL: FIRST takes nothing" % f)
        return U(el[k + 1])
    def index_shape(f, el, k):
        """INDEX|ADD INDEX ... name el[k]: name expr TYPE <allowlisted type>[(args)] GRANULARITY n [AFTER col | FIRST]; the expression follows the column-expression rule"""
        ew = [U(t) for t in el]
        if "TYPE" not in ew[k:] or "GRANULARITY" not in ew[k:]: fail("SCHEMA", "%s: skip index must be INDEX name expr TYPE {%s} GRANULARITY n" % (f, "|".join(sorted(SKIP_TYPES)))); return
        ti = ew.index("TYPE", k); gi = ew.index("GRANULARITY", ti)
        if ti + 1 >= len(el) or ew[ti + 1] not in SKIP_TYPES: fail("SCHEMA", "%s: skip index must be INDEX name expr TYPE {%s} GRANULARITY n" % (f, "|".join(sorted(SKIP_TYPES)))); return
        okgap = gi == ti + 2 or (el[ti + 2] == ("p", "(") and mparen(el, ti + 2) == gi - 1)
        tail = el[gi + 1:]
        okt = len(tail) >= 1 and tail[0][0] == "w" and tail[0][1].isdigit() and (len(tail) == 1 or (len(tail) == 3 and U(tail[1]) == "AFTER" and tail[2][0] in "wb") or (len(tail) == 2 and U(tail[1]) == "FIRST"))
        if not (okgap and okt): fail("SCHEMA", "%s: P-INDEX-TAIL: an index is exactly name expr TYPE t[(args)] GRANULARITY n [AFTER col | FIRST]" % f)
        expr_ok(f, el[k + 1:ti], "skip index")
    def act_shape(f, aw, a):
        """the shapes of the actions that have no column definition: COMMENT COLUMN [IF EXISTS] name 'text' | MATERIALIZE INDEX|PROJECTION [IF EXISTS] name
        [IN PARTITION [ID] value] | ADD PROJECTION [IF NOT EXISTS] name ( ... ) with nothing after the closing parenthesis (P-ACTION-TAIL)"""
        W_ = [U(t) for t in a]; bad = False
        if aw == ("COMMENT", "COLUMN"):
            r = a[4:] if W_[2:4] == ["IF", "EXISTS"] else a[2:]
            bad = not (len(r) == 2 and r[0][0] in "wb" and r[1][0] == "s")
        elif aw in (("MATERIALIZE", "INDEX"), ("MATERIALIZE", "PROJECTION")):
            r = a[4:] if W_[2:4] == ["IF", "EXISTS"] else a[2:]; rw = [U(t) for t in r]
            bad = not (len(r) == 1 and r[0][0] in "wb" or len(r) in (4, 5) and r[0][0] in "wb" and rw[1:3] == ["IN", "PARTITION"] and (len(r) == 4 or rw[3] == "ID"))
        elif aw == ("ADD", "PROJECTION"):
            r = a[5:] if W_[2:5] == ["IF", "NOT", "EXISTS"] else a[2:]
            bad = not (len(r) >= 3 and r[0][0] in "wb" and r[1] == ("p", "(") and mparen(r, 1) == len(r) - 1)
        if bad: fail("MIGRATION", "%s: P-ACTION-TAIL: %s is not in the exact shape the policy knows (nothing may follow it)" % (f, " ".join(aw)))
    def dsplit_all(toks):
        """dsplit that KEEPS empty pieces (a trailing or doubled comma is an error, not nothing)"""
        out, cur, d = [], [], 0
        for t in toks:
            if t == ("p", "("): d += 1
            elif t == ("p", ")"): d -= 1
            if t == ("p", ",") and d == 0: out.append(cur); cur = []
            else: cur.append(t)
        out.append(cur); return out
    guard_of = {}; mvs = []
    for i, f in enumerate(migs, 1):
        if not re.fullmatch(r"\d{4}_[a-z0-9_]+\.sql", f) or int(f[:4]) != i: fail("MIGRATION", "%s: names must be NNNN_snake_case.sql, contiguous from 0001" % f); continue
        t_ = files[f]; mig_txt[f] = t_; stt, lexerrs = lex(t_); nstmts[f] = len(stt)
        if lexerrs: fail("MIGRATION", "%s: %s" % (f, lexerrs[0])); continue
        if len(stt) != 1: fail("MIGRATION", "%s: exactly ONE statement per file (DDL is not transactional: a second statement is a half-applied file), found %d" % (f, len(stt))); continue
        st = stt[0]; W = words(st); destr = f.endswith("_destructive.sql")
        if len(st) < 4: fail("MIGRATION", "%s: P-SHORT: a statement of %d tokens is neither CREATE nor ALTER TABLE of an object" % (f, len(st))); continue
        for q in dot_problems(st, W): fail("SCHEMA", "%s: P-QUALIFIED: a dot outside the three allowed positions (the object, TO <target>, FROM/JOIN <source>), each of which must be %s.<name>: no other qualified name, no tuple access" % (f, APP_DB)); break
        if any(W[k] == "ON" and W[k + 1] == "CLUSTER" for k in range(len(W) - 1) if st[k][0] == "w"): fail("MIGRATION", "%s: P-CLUSTER: ON CLUSTER is refused (README: a single node; replication and Keeper are a deliberate later switch, not a migration)" % f)
        bad = FORBID & {w for t, w in zip(st, W) if t[0] == "w"}
        if bad: fail("MIGRATION", "%s: forbidden word(s) %s (no grants, drops, transactions, USE, SET, databases)" % (f, sorted(bad)))
        if re.search(r"/\*!", t_): fail("MIGRATION", "%s: executable comment" % f)
        if re.search(r"(?im)^--\s*(\+migrate down|down\b)", t_): fail("MIGRATION", "%s: forward-only: no down section" % f)
        if any((unq(t).upper() if t[0] in "wb" else "") in ("APP_META", "SYSTEM", "DEFINER", "SECURITY") for t in st): fail("MIGRATION", "%s: a migration may not name app_meta, system, DEFINER or SQL SECURITY" % f)
        for msg in expr_problems(st, W, mvhead=(W[:2] == ["CREATE", "MATERIALIZED"])): fail("SCHEMA", "%s: %s" % (f, msg))
        # ---- head: CREATE [MATERIALIZED] TABLE|VIEW [IF NOT EXISTS] app.x   |   ALTER TABLE app.x
        j = 0; mv = False
        if W[0] == "CREATE":
            j = 1
            if W[j] == "MATERIALIZED": mv = True; j += 1
            if W[j] != ("VIEW" if mv else "TABLE"): fail("MIGRATION", "%s: only CREATE TABLE and CREATE MATERIALIZED VIEW are allowed (got CREATE %s)" % (f, W[j])); continue
            j += 1
            if W[j:j + 3] == ["IF", "NOT", "EXISTS"]: j += 3
        elif W[0] == "ALTER" and W[1] == "TABLE": j = 2
        else: fail("MIGRATION", "%s: a migration is CREATE TABLE, CREATE MATERIALIZED VIEW or ALTER TABLE, not %s" % (f, " ".join(W[:2]))); continue
        if not (len(st) > j + 2 and st[j + 1] == ("p", ".") and unq(st[j]).lower() == APP_DB): fail("MIGRATION", "%s: the object must be named app.<name> (no default database, no other database)" % f); continue
        tn = unq(st[j + 2]).lower(); j += 3
        if W[0] == "ALTER":
            acts = dsplit_all(st[j:]); T0 = tn
            if not st[j:] or any(not a for a in acts): fail("MIGRATION", "%s: P-ALTER-EMPTY: an ALTER needs at least one action and no empty action (a leading, doubled or trailing comma)" % f); continue
            if destr:
                gms = re.findall(r"(?m)^--\s*guard:\s*app\.(\w+)\s*$", t_)
                if len(acts) != 1: fail("MIGRATION", "%s: a destructive migration holds exactly ONE action (found %d): one table, one change, one guard" % (f, len(acts)))
                if len(gms) != 1 or gms[0].lower() != tn: fail("MIGRATION", "%s: a destructive migration needs a '-- guard: app.%s' line naming its table" % (f, tn))
                else: guard_of[f] = tn
            for a in acts:
                aw = tuple(U(t) for t in a[:2])
                if aw not in (ALTER_DESTRUCTIVE if destr else ALTER_OK):
                    fail("MIGRATION", "%s: ALTER action %s is not on the %sallowlist %s" % (f, " ".join(aw) or "?", "destructive " if destr else "", sorted(" ".join(x) for x in (ALTER_DESTRUCTIVE if destr else ALTER_OK)))); continue
                if aw == ("ADD", "PROJECTION") and "FROM" in [U(t) for t in a]: fail("MIGRATION", "%s: a projection may not have a FROM" % f)
                bt = BAD_TRAIL & set(top_words(a))
                if bt: fail("MIGRATION", "%s: P-TRAILING: %s inside an ALTER action (no per-query SETTINGS, FORMAT, INTO OUTFILE or ON CLUSTER)" % (f, sorted(bt)))
                if aw == ("ADD", "COLUMN"): coldef(f, a, 5 if [U(t) for t in a[2:5]] == ["IF", "NOT", "EXISTS"] else 2, alter=True)
                if aw == ("ADD", "INDEX"): index_shape(f, a, 5 if [U(t) for t in a[2:5]] == ["IF", "NOT", "EXISTS"] else 2)
                act_shape(f, aw, a)
            for nm_ in re.findall(r"ADD\s+INDEX\s+(?:IF\s+NOT\s+EXISTS\s+)?(\w+)", t_, re.I): skip_idx.add((tn, nm_.lower()))
            for nm_ in re.findall(r"ADD\s+PROJECTION\s+(?:IF\s+NOT\s+EXISTS\s+)?(\w+)", t_, re.I): projections.setdefault(tn, {})[nm_.lower()] = 1
            continue
        if destr: fail("MIGRATION", "%s: a destructive migration is an ALTER TABLE" % f); continue
        if mv:
            if W[j] != "TO" or not (st[j + 2] == ("p", ".") and unq(st[j + 1]).lower() == APP_DB) or W[j + 4:j + 6] != ["AS", "SELECT"]: fail("SCHEMA", "%s: a materialized view must read TO app.<table> AS SELECT (an implicit .inner table cannot be addressed or backed up on its own)" % f); continue
            tgt = unq(st[j + 3]).lower()
            mvs.append((f, tn, tgt, [unq(st[k + 3]).lower() for k, w in enumerate(W) if st[k][0] == "w" and w in ("FROM", "JOIN") and k + 3 < len(st)]))
            if tgt not in tables: fail("SCHEMA", "%s: the TO target app.%s is not a table created by an earlier migration" % (f, tgt))
            nfrom = 0
            mb = BAD_TRAIL | {"UNION", "INTERSECT", "EXCEPT", "WITH", "POPULATE"}
            bw = sorted(mb & {w for t, w in zip(st, W) if t[0] == "w"})
            if bw: fail("SCHEMA", "%s: P-MV-BODY: %s in a materialized view (no per-query SETTINGS, FORMAT, INTO OUTFILE, set operation or CTE)" % (f, bw))
            for k, w in enumerate(W):
                if st[k][0] == "w" and w in ("FROM", "JOIN"):
                    d = 0
                    for t in st[k + 4:]:
                        if t == ("p", "("): d += 1
                        elif t == ("p", ")"):
                            d -= 1
                            if d < 0: break
                        elif d == 0 and t[0] == "w" and U(t) in ("WHERE", "GROUP", "ORDER", "HAVING", "LIMIT", "JOIN", "ARRAY", "LEFT", "RIGHT", "INNER", "FULL", "CROSS", "ON", "USING", "PREWHERE", "FINAL"): break
                        elif d == 0 and t == ("p", ","): fail("SCHEMA", "%s: P-MV-COMMA-JOIN: a comma join in FROM (the second table is never checked): use an explicit JOIN of a plain app.<table>" % f); break
            for k, w in enumerate(W):
                if st[k][0] == "w" and w in ("FROM", "JOIN"):
                    nfrom += 1
                    if not (k + 3 < len(st) and st[k + 2] == ("p", ".") and unq(st[k + 1]).lower() == APP_DB and st[k + 3] != ("p", "(") and unq(st[k + 3]).lower() in tables): fail("SCHEMA", "%s: a materialized view may only read FROM/JOIN plain app.<table> of this module (no table function, no subquery)" % f)
            if nfrom == 0: fail("SCHEMA", "%s: a materialized view needs a FROM" % f)
            continue
        # ---- CREATE TABLE app.x ( columns ) clauses
        tables[tn] = st
        if st[j] != ("p", "(") or mparen(st, j) is None: fail("SCHEMA", "%s: CREATE TABLE needs an explicit column list (no AS SELECT / AS other_table)" % f); continue
        e_ = mparen(st, j); cols = {}
        for el in dsplit(st[j + 1:e_]):
            ew = [U(t) for t in el]
            if ew[0] == "PROJECTION":
                if "FROM" in ew or ew[2:5] != ["(", "SELECT", "*"] and ew[2:3] != ["("]: fail("SCHEMA", "%s: projection %s must be (SELECT ... ORDER BY ...) without FROM" % (f, el[1][1]))
                projections.setdefault(tn, {})[unq(el[1]).lower()] = 1
            elif ew[0] == "INDEX":
                if len(el) < 6: fail("SCHEMA", "%s: skip index %s must be INDEX name expr TYPE {%s} GRANULARITY n" % (f, el[1][1] if len(el) > 1 else "?", "|".join(sorted(SKIP_TYPES)))); continue
                index_shape(f, el, 1)
                skip_idx.add((tn, unq(el[1]).lower()))
            else:
                ty = coldef(f, el, 0)
                if ty is not None: cols[unq(el[0]).lower()] = ty
        rest = st[e_ + 1:]; seg = {}; cur = None; d = 0
        for t in rest:
            if t == ("p", "("): d += 1
            elif t == ("p", ")"): d -= 1
            if d == 0 and t[0] == "w" and U(t) in CLAUSES and (cur is None or U(t) not in ("BY", "KEY")) and not (U(t) == "ORDER" and False):
                cur = U(t); seg[cur] = []; continue
            if cur is None: fail("SCHEMA", "%s: unexpected tokens after the column list" % f); break
            seg[cur].append(t)
        for bad_ in ("AS", "SAMPLE"):
            if bad_ in seg: fail("SCHEMA", "%s: %s is not allowed (no CREATE TABLE ... AS, no sampling key)" % (f, bad_))
        eg = seg.get("ENGINE")
        if not eg or len(eg) != 2 or eg[0] != ("p", "=") or U(eg[1]) not in FAMILY: fail("SCHEMA", "%s: ENGINE must be one of %s (no parameters)" % (f, sorted(FAMILY)))
        dcols = {c for c, ty in cols.items() if ty.startswith("DATE")}
        pb = seg.get("PARTITION")
        if pb is not None:
            pj = "".join(U(t) if t[0] == "w" else t[1] for t in pb[1:]); pm = re.fullmatch(r"TOYYYYMM\((\w+)\)", pj)
            if not pm or pm.group(1).lower() not in dcols: fail("SCHEMA", "%s: PARTITION BY must be exactly toYYYYMM(<a Date/DateTime column of this table>) (a few dozen partitions at most), got %s" % (f, pj))
        else: fail("SCHEMA", "%s: a MergeTree table needs PARTITION BY toYYYYMM(<time column>)" % f)
        ob = ids(seg["ORDER"][1:]) if "ORDER" in seg else None
        if not ob: fail("SCHEMA", "%s: ORDER BY must be a non-empty list of plain columns (tuple() disables the primary index)" % f)
        else:
            orderby[tn] = ob
            if any(c not in cols for c in ob): fail("SCHEMA", "%s: ORDER BY names a column the table does not have" % f)
            if tn not in ORDER_PREFIX or ob[:len(ORDER_PREFIX[tn])] != ORDER_PREFIX[tn]: fail("SCHEMA", "%s: ORDER BY leading columns must match the declared expectation %s" % (f, ORDER_PREFIX.get(tn, "(none declared for this table: add it to ORDER_PREFIX)")))
            if "PRIMARY" in seg:
                pk = ids(seg["PRIMARY"][1:])
                if not pk or ob[:len(pk)] != pk: fail("SCHEMA", "%s: PRIMARY KEY must be absent or a non-empty prefix of ORDER BY" % f)
        tg = seg.get("TTL")
        if not tg: fail("SCHEMA", "%s: a MergeTree table needs a TTL ... DELETE (no TTL = unbounded growth)" % f)
        else:
            tj = "".join(U(t) if t[0] == "w" else t[1] for t in tg); tm = re.fullmatch(r"(\w+)\+INTERVAL(\d+)(DAY|WEEK|MONTH|YEAR)DELETE", tj)
            if not tm or tm.group(1).lower() not in dcols: fail("SCHEMA", "%s: TTL must be <time column> + INTERVAL n DAY|WEEK|MONTH|YEAR DELETE (no TO DISK/VOLUME, no seconds), got %s" % (f, tj))
            elif int(tm.group(2)) * UNIT_DAYS[tm.group(3)] < MIN_TTL: fail("SCHEMA", "%s: TTL %s is shorter than the minimum retention of %d days in settings.table" % (f, tj, MIN_TTL))
        sg = seg.get("SETTINGS", [])
        for el in dsplit(sg):
            if len(el) != 3 or el[1] != ("p", "=") or el[0][1].lower() not in ENGINE_SETTINGS or el[2][0] != "w" or not el[2][1].isdigit(): fail("SCHEMA", "%s: table SETTINGS may only set %s to a number (no disk, storage_policy or other setting)" % (f, sorted(ENGINE_SETTINGS)))
        if "COMMENT" in seg and not (len(seg["COMMENT"]) == 1 and seg["COMMENT"][0][0] == "s"): fail("SCHEMA", "%s: P-TRAILING: the table COMMENT must be exactly one string literal" % f)
        for cl in seg:
            if cl not in ("ENGINE", "PARTITION", "ORDER", "PRIMARY", "TTL", "SETTINGS", "COMMENT", "AS", "SAMPLE"): fail("SCHEMA", "%s: clause %s is not allowed" % (f, cl))

    # ---- rollup integrity across ALL migrations: a second MV into one target double counts every row; an MV that writes into a table another
    # MV reads from (or into its own source) is a cycle or a re-count.
    by_tgt = {}
    for f, name, tgt, srcs in mvs: by_tgt.setdefault(tgt, []).append(f)
    for tgt, fs in sorted(by_tgt.items()):
        if len(fs) > 1: fail("SCHEMA", "%s: more than one materialized view writes into app.%s (every row would be rolled up %d times)" % (", ".join(fs), tgt, len(fs)))
    all_src = {s_ for _, _, _, srcs in mvs for s_ in srcs}
    for f, name, tgt, srcs in mvs:
        if tgt in srcs: fail("SCHEMA", "%s: a materialized view may not write into its own source app.%s" % (f, tgt))
        elif tgt in all_src: fail("SCHEMA", "%s: app.%s is the source of another materialized view (a chain re-counts rows)" % (f, tgt))
    if not migs: fail("MIGRATION", "no migrations")
    return errs, {"tables": tables, "orderby": orderby, "projections": projections, "skip_idx": skip_idx, "guard_of": guard_of, "mig_txt": mig_txt, "statements": nstmts}


class SelfError(Exception):
    """the policy could not judge (nothing to classify, or a file it cannot read): never a pass, never a finding; exit status 2"""


def read_dir(d, digests=None):
    """{name: text} of every *.sql in d, read ONE way for every caller (strict UTF-8, no newline translation). When `digests` is a dict it receives name -> sha256 of the
    EXACT bytes classified. A directory that cannot be read, a file that cannot be decoded, a *.sql that is a directory, a file with no statement, or no migration
    at all is a SelfError."""
    try: names = sorted(f for f in os.listdir(d) if f.endswith(".sql"))
    except OSError as e: raise SelfError("cannot list %s: %s" % (d, e))
    if not names: raise SelfError("no migration files in %s" % d)
    files = {}
    for f in names:
        try:
            with open(os.path.join(d, f), "rb") as fh: raw = fh.read()
            files[f] = raw.decode("utf-8")
        except (OSError, UnicodeDecodeError) as e: raise SelfError("cannot read %s as UTF-8: %s" % (f, e))
        if digests is not None: digests[f] = hashlib.sha256(raw).hexdigest()
        if not lex(files[f])[0] and not lex(files[f])[1]: raise SelfError("%s holds no statement (empty or only comments)" % f)
    return files


def verdict(d, min_ttl=MIN_TTL_DAYS, digests=None):
    """(rc, errs, facts, names): rc 0 clean, 1 findings, 2 the policy could not judge (a SelfError). The runner's policy service (main) and the check
    (clickhouse-check.sh) both call exactly this."""
    try: files = read_dir(d, digests)
    except SelfError as e: return 2, [("POLICY", "P-SELF: %s" % e)], None, []
    errs, facts = classify(files, min_ttl)
    return (1 if errs else 0), errs, facts, sorted(files)


def verdict_text(digests, names, counts):
    """the verdict file: the policy file's own sha256 first, then one `sha256  name  statements=N` line per migration, in name order. N is the number of statements the
    policy's own lexer found in the file: the runner accepts only 1, because the pinned client executes EVERY statement it is handed (no client option limits it)"""
    with open(os.path.abspath(__file__), "rb") as fh: me = hashlib.sha256(fh.read()).hexdigest()
    body = "%s  migration_policy.py\n" % me + "".join("%s  %s  statements=%d\n" % (digests[f], f, counts.get(f, 0)) for f in names)
    return body + "verdict-sha256  %s\n" % hashlib.sha256(body.encode("utf-8")).hexdigest()   # the integrity trailer: the runner refuses a verdict whose body does not hash to it


def remove_stale(path):
    """a verdict of an earlier run never survives a run that did not accept: removed on every non-accepting exit (under the lock)"""
    for q in (path, path + ".tmp"):
        try: os.unlink(q)
        except FileNotFoundError: pass


class LockBusy(Exception): pass


def take_lock(path):
    """the single-writer lock: an flock(LOCK_EX) on PATH.lock, held for the whole classify-and-write and never unlinked (an unlink would let two runs lock two different inodes).
    The kernel drops it when the process dies, so a crashed run leaves nothing to clean up: a lock FILE with no holder is not a lock. Waits up to MIGRATION_POLICY_LOCK_WAIT seconds
    (default 60) for a live holder, then LockBusy. A waiter that gets the lock classifies the same files and writes the same bytes. Returns the open fd (closed with the process)."""
    wait = float(os.environ.get("MIGRATION_POLICY_LOCK_WAIT", "60"))
    lp = path + ".lock"
    fd = os.open(lp, os.O_RDWR | os.O_CREAT, 0o600)
    end = time.monotonic() + wait
    while True:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB); break
        except BlockingIOError:
            if time.monotonic() >= end:
                os.close(fd); raise LockBusy("another policy run holds %s (waited %gs); it is the one writer of the verdict, this run writes nothing" % (lp, wait))
            time.sleep(0.02)
    os.ftruncate(fd, 0); os.write(fd, ("%d\n" % os.getpid()).encode())
    return fd


# The umask is read ONCE, at import before any thread exists: setting it to 0 inside a function is a process-wide window (CWE-362).
_UMASK = os.umask(0); os.umask(_UMASK)


def write_temp(path, text):
    """write TEXT to a fresh same-directory temp file for PATH (mkstemp: O_EXCL, never a predictable name) and return its name; the caller os.replaces it into PATH. Refuses a symlink at PATH."""
    if os.path.islink(path):
        raise OSError("refusing to write through a symlink: %s" % path)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path) or ".", prefix="." + os.path.basename(path) + ".")
    try:
        os.fchmod(fd, 0o666 & ~_UMASK)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text); fh.flush(); os.fsync(fh.fileno())
    except BaseException:
        try: os.unlink(tmp)
        except OSError: pass
        raise
    return tmp


def main(argv):
    """exit 0 clean, 1 findings, 2 the policy could not judge (SelfError, an internal exception, usage). With --verdict, only exit 0 leaves a verdict file."""
    want = len(argv) == 3 and argv[0] == "--verdict"
    if not (want or len(argv) == 1) or not os.path.isdir(argv[1] if want else argv[0]):
        print("REFUSE: policy: usage: migration_policy.py DIR | --verdict DIR VERDICT_FILE", file=sys.stderr); return 2
    d = argv[1] if want else argv[0]
    if want and os.path.islink(argv[2]):
        print("REFUSE: policy: P-SELF: the verdict path is a symlink: %s" % argv[2], file=sys.stderr); return 2
    lk = None
    try:
        if want: lk = take_lock(argv[2])
        digests = {}
        rc, errs, facts, names = verdict(d, MIN_TTL_DAYS, digests)
        if rc == 2:
            if want: remove_stale(argv[2])
            for rule, msg in errs: print("REFUSE: policy: %s [%s]" % (msg, rule), file=sys.stderr)
            return 2
        for rule, msg in errs: print("REFUSE: statements: %s [%s]" % (msg, rule), file=sys.stderr)
        if errs:
            if want: remove_stale(argv[2])
            return 1
        if want:
            tmp = write_temp(argv[2], verdict_text(digests, names, facts["statements"]))
            os.replace(tmp, argv[2])
            print("policy: %d migrations accepted, verdict written" % len(names))
        return 0
    except LockBusy as e:
        print("REFUSE: policy: P-LOCK: %s" % e, file=sys.stderr); return 2
    except Exception as e:  # noqa: BLE001 - fail closed on anything, name it, leave no verdict
        print("REFUSE: policy: P-SELF: internal error %s: %s" % (type(e).__name__, e), file=sys.stderr)
        if want:
            try: remove_stale(argv[2])
            except OSError: pass
        return 2
    finally:
        if lk is not None: os.close(lk)


if __name__ == "__main__": sys.exit(main(sys.argv[1:]))
