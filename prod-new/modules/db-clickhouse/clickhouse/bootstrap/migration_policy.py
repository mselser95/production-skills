#!/usr/bin/env python3
"""migration_policy.py - the ONE classifier for a migrations directory. Two callers, one verdict:
  * scripts/clickhouse-check.sh imports classify() (the hermetic check);
  * clickhouse/bootstrap/migrate.sh (the runner) runs `python3 -I migration_policy.py DIR` BEFORE it connects to anything; where the
    runner's image has no python3, dc() in lib.sh runs it on the host and hands the runner a RECEIPT (sha256 over this file and every
    migration, `--receipt DIR`) that the runner recomputes with sha256sum; no valid receipt, no run.
Allowlist over the PARSED statement (a token stream: whitespace, comments and line breaks never matter). Usage:
  migration_policy.py DIR            exit 0 clean / 1 findings / 2 the policy could not judge (unreadable, undecodable, no migration), one 'REFUSE: policy: <rule>: <why>' line per finding on stderr
  migration_policy.py --receipt DIR  prints the receipt on success, same refusals otherwise
"""
import hashlib, os, re, sys

MIN_TTL_DAYS = 30  # equals `schema ttl_min_days` in conf/settings.table (the check compares them)
WORD = re.compile(r"@@?[A-Za-z0-9_.$]+|[A-Za-z_$][A-Za-z0-9_$]*|\d+(?:\.\d+)?")
HEREDOC = re.compile(r"\$([A-Za-z0-9_]*)\$")
WS = " \t\n\r\f\v"   # ASCII only: whether the server also treats U+00A0 and friends as whitespace is NOT proven, so they are refused (P-LEX)


def lex(text):
    """A hand-written scanner that follows the server's lexer (src/Parsers/Lexer.cpp, read on master; the pinned 26.8 line is not diffed):
    `--` is a comment with NO space needed; `#` and `#!` are comments only before a space or `!` (else the server returns an Error token);
    `/* */` NESTS; a backslash escapes in '...', "..." and `...`, a doubled quote is a quote; $tag$...$tag$ is a heredoc string (a `$` with
    no closing delimiter is a bare word). A line comment ends at \n OR \r here (the server's ends at \n only: ending earlier can only make
    this scanner see MORE code than the server does, never less). Returns (statements, problems): problems are P-LEX findings (unterminated
    literal or comment, a lone `#`, a character outside printable ASCII outside a literal or comment)."""
    out, cur, errs, i, n = [], [], [], 0, len(text)
    while i < n:
        c = text[i]
        if c in WS: i += 1; continue
        if text.startswith("--", i) or (c == "#" and text[i + 1:i + 2] in (" ", "!")):
            while i < n and text[i] not in "\r\n": i += 1
            continue
        if text.startswith("/*", i):
            depth, k = 1, i + 2
            while k < n and depth:
                if text.startswith("/*", k): depth += 1; k += 2
                elif text.startswith("*/", k): depth -= 1; k += 2
                else: k += 1
            if depth: errs.append("P-LEX: an unterminated /* comment (the server refuses it)"); return out + ([cur] if cur else []), errs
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
            cur.append(("b" if c == "`" else "s", text[i:k + 1])); i = k + 1; continue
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
        if c == "#": errs.append("P-LEX: a '#' that is not followed by a space or '!' is not a comment (the server returns an Error token)")
        elif not (32 <= ord(c) < 127): errs.append("P-LEX: character U+%04X outside printable ASCII outside a literal or comment (BOM, no-break space, control: not proven to be whitespace to the server)" % ord(c))
        cur.append(("p", c)); i += 1
    if cur: out.append(cur)
    return out, errs


def tokenize(text): return lex(text)[0]


def U(t): return t[1].upper() if t[0] == "w" else t[1]


def unq(t):
    if t[0] == "s": return t[1][1:-1].replace("''", "'")
    if t[0] == "b": return t[1][1:-1].replace("``", "`")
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


def classify(files, min_ttl=MIN_TTL_DAYS):
    """The verdict. Any exception inside the classifier is a refusal (P-INTERNAL), never a crash and never a pass."""
    try: return _classify(files, min_ttl)
    except Exception as e:  # noqa: BLE001 - fail closed on anything, name it
        return [("MIGRATION", "P-INTERNAL: the classifier failed on this input (%s: %s); refused" % (type(e).__name__, e))], {"tables": {}, "orderby": {}, "projections": {}, "skip_idx": set(), "guard_of": {}, "mig_txt": {}}


def _classify(files, min_ttl=MIN_TTL_DAYS):
    """files: {name: text}. Returns (errors [(rule, message)], facts {tables, orderby, projections, skip_idx, guard_of})."""
    errs = []
    def fail(rule, msg): errs.append((rule, msg))
    migs = sorted(f for f in files if f.endswith(".sql")); mig_txt = {}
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
    def coldef(f, el, k):
        """one column definition (CREATE element or ALTER ADD COLUMN) whose NAME is el[k]: the type head is on the allowlist (the same list for
        both entry points), no Float for a money-like name, and no column-level TTL / EPHEMERAL / PRIMARY KEY / SETTINGS (a column TTL
        silently resets a column to its default after the interval: a delete the TTL rule on the table never sees). Returns the type word."""
        if len(el) < k + 2 or not (el[k][0] in "wb" or el[k][1][:1] == '"') or el[k + 1][0] != "w" or U(el[k + 1]) not in COL_TYPES:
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
        return U(el[k + 1])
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
        t_ = files[f]; mig_txt[f] = t_; stt, lexerrs = lex(t_)
        if lexerrs: fail("MIGRATION", "%s: %s" % (f, lexerrs[0])); continue
        if len(stt) != 1: fail("MIGRATION", "%s: exactly ONE statement per file (DDL is not transactional: a second statement is a half-applied file), found %d" % (f, len(stt))); continue
        st = stt[0]; W = words(st); destr = f.endswith("_destructive.sql")
        if len(st) < 4: fail("MIGRATION", "%s: P-SHORT: a statement of %d tokens is neither CREATE nor ALTER TABLE of an object" % (f, len(st))); continue
        if any(W[k] == "ON" and W[k + 1] == "CLUSTER" for k in range(len(W) - 1) if st[k][0] == "w"): fail("MIGRATION", "%s: P-CLUSTER: ON CLUSTER is refused (README: a single node; replication and Keeper are a deliberate later switch, not a migration)" % f)
        bad = FORBID & {w for t, w in zip(st, W) if t[0] == "w"}
        if bad: fail("MIGRATION", "%s: forbidden word(s) %s (no grants, drops, transactions, USE, SET, databases)" % (f, sorted(bad)))
        if re.search(r"/\*!", t_): fail("MIGRATION", "%s: executable comment" % f)
        if re.search(r"(?im)^--\s*(\+migrate down|down\b)", t_): fail("MIGRATION", "%s: forward-only: no down section" % f)
        if any(w in ("APP_META", "SYSTEM", "DEFINER", "SECURITY") for t, w in zip(st, W) if t[0] == "w"): fail("MIGRATION", "%s: a migration may not name app_meta, system, DEFINER or SQL SECURITY" % f)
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
        if not (len(st) > j + 2 and st[j + 1] == ("p", ".") and unq(st[j]).lower() == "app"): fail("MIGRATION", "%s: the object must be named app.<name> (no default database, no other database)" % f); continue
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
                if aw == ("ADD", "COLUMN"): coldef(f, a, 5 if [U(t) for t in a[2:5]] == ["IF", "NOT", "EXISTS"] else 2)
                if aw == ("ADD", "INDEX"):
                    aW = [U(t) for t in a]
                    if "TYPE" not in aW or aW[aW.index("TYPE") + 1:aW.index("TYPE") + 2] == [] or aW[aW.index("TYPE") + 1] not in SKIP_TYPES or "GRANULARITY" not in aW: fail("SCHEMA", "%s: skip index must be INDEX name expr TYPE {%s} GRANULARITY n (ALTER too)" % (f, "|".join(sorted(SKIP_TYPES))))
            for nm_ in re.findall(r"ADD\s+INDEX\s+(?:IF\s+NOT\s+EXISTS\s+)?(\w+)", t_, re.I): skip_idx.add((tn, nm_.lower()))
            for nm_ in re.findall(r"ADD\s+PROJECTION\s+(?:IF\s+NOT\s+EXISTS\s+)?(\w+)", t_, re.I): projections.setdefault(tn, {})[nm_.lower()] = 1
            continue
        if destr: fail("MIGRATION", "%s: a destructive migration is an ALTER TABLE" % f); continue
        if mv:
            if W[j] != "TO" or not (st[j + 2] == ("p", ".") and unq(st[j + 1]).lower() == "app") or W[j + 4:j + 6] != ["AS", "SELECT"]: fail("SCHEMA", "%s: a materialized view must read TO app.<table> AS SELECT (an implicit .inner table cannot be addressed or backed up on its own)" % f); continue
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
                    if not (k + 3 < len(st) and st[k + 2] == ("p", ".") and unq(st[k + 1]).lower() == "app" and st[k + 3] != ("p", "(") and unq(st[k + 3]).lower() in tables): fail("SCHEMA", "%s: a materialized view may only read FROM/JOIN plain app.<table> of this module (no table function, no subquery)" % f)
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
                if len(el) < 6 or "TYPE" not in ew or ew[ew.index("TYPE") + 1] not in SKIP_TYPES or "GRANULARITY" not in ew: fail("SCHEMA", "%s: skip index %s must be INDEX name expr TYPE {%s} GRANULARITY n" % (f, el[1][1], "|".join(sorted(SKIP_TYPES)))); continue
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
    return errs, {"tables": tables, "orderby": orderby, "projections": projections, "skip_idx": skip_idx, "guard_of": guard_of, "mig_txt": mig_txt}


def receipt(d, files):
    """sha256 over, in order, the classifier and every migration, each as name NUL byte-length NUL content NUL (renaming, adding, or moving bytes
    across a file boundary changes it). migrate.sh recomputes the same stream with sha256sum."""
    h = hashlib.sha256()
    for name, path in [("migration_policy.py", os.path.abspath(__file__))] + [(f, os.path.join(d, f)) for f in sorted(files)]:
        blob = open(path, "rb").read(); h.update(name.encode() + b"\0" + str(len(blob)).encode() + b"\0" + blob + b"\0")
    return h.hexdigest()


class SelfError(Exception): pass


def read_dir(d):
    """{name: text} of every *.sql in d, read ONE way for every caller (strict UTF-8, no newline translation). A directory that cannot be read,
    a file that cannot be decoded, a *.sql that is a directory, a file with no statement at all, or no migration at all is a SelfError."""
    try: names = sorted(f for f in os.listdir(d) if f.endswith(".sql"))
    except OSError as e: raise SelfError("cannot list %s: %s" % (d, e))
    if not names: raise SelfError("no migration files in %s" % d)
    files = {}
    for f in names:
        try:
            with open(os.path.join(d, f), encoding="utf-8", errors="strict", newline="") as fh: files[f] = fh.read()
        except (OSError, UnicodeDecodeError) as e: raise SelfError("cannot read %s as UTF-8: %s" % (f, e))
        if not lex(files[f])[0] and not lex(files[f])[1]: raise SelfError("%s holds no statement (empty or only comments)" % f)
    return files


def verdict(d, min_ttl=MIN_TTL_DAYS):
    """(rc, errs, facts, names): rc 0 clean, 1 findings, 2 the policy could not judge (a SelfError). The runner (main) and the check
    (clickhouse-check.sh) both call exactly this."""
    try: files = read_dir(d)
    except SelfError as e: return 2, [("POLICY", "P-SELF: %s" % e)], None, []
    errs, facts = classify(files, min_ttl)
    return (1 if errs else 0), errs, facts, sorted(files)


def main(argv):
    want = bool(argv) and argv[0] == "--receipt"
    d = argv[1] if want and len(argv) > 1 else (argv[0] if argv and not want else "")
    if not d or not os.path.isdir(d): print("REFUSE: policy: usage: migration_policy.py [--receipt] DIR", file=sys.stderr); return 2
    rc, errs, _, names = verdict(d)
    if rc == 2:
        for rule, msg in errs: print("REFUSE: policy: %s [%s]" % (msg, rule), file=sys.stderr)
        return 2
    for rule, msg in errs: print("REFUSE: statements: %s [%s]" % (msg, rule), file=sys.stderr)
    if errs: return 1
    if want: print(receipt(d, names))
    return 0


if __name__ == "__main__": sys.exit(main(sys.argv[1:]))
