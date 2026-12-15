#!/usr/bin/env python3
"""db_outbox_check.py - the static gate of the transactional outbox (driven by db-outbox-check.sh).

  db_outbox_check.py [--db-dir DIR]

Reads the outbox overlay under DIR (default: ../db next to this file) and PARSES it; nothing is matched as text.
SQL goes through db/py/sqlclass.py, the SAME reader the migration runner uses, so what this check accepts is what the
runner executes. Python (the relay) goes through `ast`; YAML through PyYAML.

RULES (each finding is `FAIL <RULE> <file>:<line>: <reason>`):
  MIG-FILES      the migrations are NNNN_snake.sql, contiguous from 0001, and every statement is of an allowed kind
  TABLE          outbox.outbox has the required columns with their types, nullability and defaults; id is a GENERATED
                 ALWAYS identity primary key; published_at is nullable; UNIQUE (dedup_key) and UNIQUE (key, seq);
                 a CHECK caps octet_length(payload::text)
  INDEX          the three indexes the relay and the cleanup depend on, with their partial predicates
  VACUUM         the storage options make autovacuum run at a small dead fraction (scale factor at most 0.05)
  GUARDS         the insert / update / delete triggers exist (BEFORE ... FOR EACH ROW) and their functions: the insert
                 function forces every bookkeeping column, the update function compares EXACTLY the immutable columns,
                 the delete function refuses a row with published_at IS NULL
  ROLES          outbox-roles.sql, evaluated as a privilege matrix: the writer role INSERT only, the relay role
                 SELECT/UPDATE/DELETE only, backup SELECT, nobody else, no PUBLIC, no ALL, the relay role has no
                 attribute that widens it
  ACLCHECK       outbox/bootstrap/outbox-acl-check.sql, the check an operator runs against a LIVE database: it reads the lock-taking built-ins
                 from pg_catalog by name pattern (every overload, not a hand list), the roles (any login role that can CONNECT, plus any with outbox table or column rights), the verdict
                 from has_function_privilege (inheritance and PUBLIC included), allows exactly what outbox-roles.sql grants, fails when it
                 checked nothing, and ends in a failing statement unless it passed; the README names it and a live case runs it
  LEDGER         outbox/bootstrap/15-ledger.sql: the migration ledger is owned by a role nobody logs in as; the migrator may only SELECT
                 the table and EXECUTE the SECURITY DEFINER record function, whose search_path is pinned
  RELAY-SQL      the statements relay.py runs: the claim has FOR UPDATE ... SKIP LOCKED, the pending/status/due
                 predicates, the horizon predicate, the head flag (a partial-index poll of heads, no walk over keys), ORDER BY txid, id and a LIMIT;
                 the mark and the failure update set only bookkeeping and guard published_at IS NULL; the cleanup
                 deletes only rows with published_at IS NOT NULL (top level AND subselect), bounded and SKIP LOCKED
  RELAY-FLOW     in Relay.cycle the sink publish comes BEFORE the one store.finish (the mark), the finish is the only
                 mark call, and the BaseException path rolls back
  CLIENT         CLIENT.md's example transaction holds a business write AND the outbox INSERT between BEGIN and
                 COMMIT and sets none of the bookkeeping columns
  COMPOSE        compose.outbox.yml adds only the relay secret and the three read-only mounts
  CLAIMS         the docs (README, CLIENT, relay.py, migration 0001) never promise a monotone publish order, and CLIENT.md
                 tells a consumer to keep no txid/id high-water mark
  OBS            every alert has severity/summary/description/runbook, its runbook anchor is a heading of the RUNBOOK,
                 at least one FIRING test case (a non-empty exp_alerts list) and one QUIET case (`exp_alerts: []`; an
                 omitted, bare or null exp_alerts is UNDECLARED and does not count); every metric an expression uses is
                 in a required-metrics file and every required metric is used

THREAT MODEL. This guards against mistakes and drift in the module's own files and in a service's copy of them (a
migration edited, a grant widened, a predicate dropped, a test deleted). It is not a defence against an author who
rewrites the check; the live lane (scripts/db-outbox-live.sh) proves the behaviours against a real server.

Exit: 0 clean | 1 findings | 2 usage or a file the check needs is unreadable (nothing was checked).
"""
import ast
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
dbdir = os.path.join(HERE, "..", "db")
a = sys.argv[1:]
while a:
    if a[0] == "--db-dir" and len(a) > 1:
        dbdir, a = a[1], a[2:]
    else:
        print("usage: db_outbox_check.py [--db-dir DIR]", file=sys.stderr)
        sys.exit(2)
dbdir = os.path.abspath(dbdir)
sys.path.insert(0, os.path.join(dbdir, "py"))
try:
    import sqlclass as S
except ImportError:
    print("db-outbox-check: cannot import db/py/sqlclass.py from %s" % dbdir, file=sys.stderr)
    sys.exit(2)
try:
    import yaml
except ImportError:
    print("db-outbox-check: python3 with PyYAML is required", file=sys.stderr)
    sys.exit(2)

OB = os.path.join(dbdir, "outbox")
findings, rules_run = [], set()


def fail(rule, where, msg):
    findings.append("FAIL %s %s: %s" % (rule, where, msg))


def rel(p):
    return os.path.relpath(p, dbdir)


def read(path):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read()
    except OSError as e:
        print("db-outbox-check: cannot read %s (%s)" % (path, e.strerror), file=sys.stderr)
        sys.exit(2)


def N(toks):
    return S.norm(toks)


def split_args(toks):
    """the comma-separated token lists inside the first top-level (...) of toks"""
    depth, out, cur, seen = 0, [], [], False
    for t in toks:
        if t[0] == "punct" and t[1] == "(":
            depth += 1
            seen = True
            if depth == 1:
                continue
        elif t[0] == "punct" and t[1] == ")":
            depth -= 1
            if depth == 0 and seen:
                out.append(cur)
                return [x for x in out if x]
        if seen and depth >= 1:
            if depth == 1 and t[0] == "punct" and t[1] == ",":
                out.append(cur)
                cur = []
            else:
                cur.append(t)
    return [x for x in out if x]


def qname(toks, i):
    """(schema.name lower-cased, next index) for a name starting at toks[i]"""
    a = toks[i][1].lower()
    if i + 2 < len(toks) and toks[i + 1][1] == ".":
        return a + "." + toks[i + 2][1].lower(), i + 3
    return a, i + 1


# ---------------------------------------------------------------------------------------------------------------
def rule_migrations():
    rules_run.add("MIG-FILES")
    d = os.path.join(OB, "migrations")
    try:
        names = sorted(f for f in os.listdir(d) if f.endswith(".sql"))
    except OSError:
        fail("MIG-FILES", rel(d), "the migrations directory is missing")
        return {}
    allsql = {}
    for i, f in enumerate(names, 1):
        m = re.match(r"^([0-9]{4})_[a-z0-9_]+\.sql$", f)
        if not m or int(m.group(1)) != i:
            fail("MIG-FILES", rel(os.path.join(d, f)), "expected %04d_snake_case.sql (contiguous from 0001)" % i)
        ok, bad = S.parse_migration(read(os.path.join(d, f)))
        for ln, why in bad:
            fail("MIG-FILES", "%s:%d" % (rel(os.path.join(d, f)), ln), why)
        allsql[f] = ok
    if not names:
        fail("MIG-FILES", rel(d), "no migration files")
    return allsql


COLS = {  # name -> (type words, NOT NULL required, words that must appear in the definition)
    "id": (["BIGINT"], True, ["GENERATED", "ALWAYS", "AS", "IDENTITY", "PRIMARY", "KEY"]),
    "txid": (["XID8"], True, ["DEFAULT", "pg_current_xact_id"]),
    "key": (["TEXT"], True, []), "seq": (["BIGINT"], True, []), "topic": (["TEXT"], True, []),
    "event_type": (["TEXT"], True, []), "payload": (["JSONB"], True, []), "headers": (["JSONB"], True, []),
    "dedup_key": (["UUID"], True, []), "created_at": (["TIMESTAMPTZ"], True, []),
    "status": (["TEXT"], True, ["CHECK"]), "head": (["BOOLEAN"], True, ["DEFAULT", "false"]), "attempts": (["INTEGER"], True, []),
    "next_attempt_at": (["TIMESTAMPTZ"], True, []), "last_error": (["TEXT"], False, []),
    "published_at": (["TIMESTAMPTZ"], False, []),
}


def rule_table(allsql):
    rules_run.add("TABLE")
    found = False
    for f, ok in allsql.items():
        for kind, st in ok:
            if kind != "CREATE TABLE":
                continue
            w = st.words()
            i = w.index("TABLE") + 1
            if w[i:i + 3] == ["IF", "NOT", "EXISTS"]:
                i += 3
            name, j = qname(st.toks, i)
            if name != "outbox.outbox":
                continue
            found = True
            where = "%s:%d" % (f, st.line)
            items = split_args(st.toks[j:])
            cols, cons = {}, []
            for it in items:
                head = it[0][1].upper() if it[0][0] == "word" else ""
                if head in ("CONSTRAINT", "UNIQUE", "CHECK", "PRIMARY", "FOREIGN"):
                    cons.append(it)
                else:
                    cols[it[0][1].lower()] = it
            for c, (typ, nn, extra) in COLS.items():
                it = cols.get(c)
                if it is None:
                    fail("TABLE", where, "column %s is missing" % c)
                    continue
                ws = [t[1].upper() if t[0] == "word" else t[1] for t in it[1:]]
                if ws[:len(typ)] != typ:
                    fail("TABLE", where, "column %s must be %s, found %s" % (c, " ".join(typ), " ".join(ws[:2])))
                has_nn = any(x == "NOT" and y == "NULL" for x, y in zip(ws, ws[1:]))
                if nn and not has_nn and "PRIMARY" not in ws:
                    fail("TABLE", where, "column %s must be NOT NULL" % c)
                if not nn and has_nn:
                    fail("TABLE", where, "column %s must be nullable (NULL means unpublished)" % c)
                low = [x.lower() for x in ws]
                for e in extra:
                    if e.lower() not in low:
                        fail("TABLE", where, "column %s lacks %s" % (c, e))
            extra_cols = set(cols) - set(COLS)
            if extra_cols:
                fail("TABLE", where, "unexpected columns %s (a new column is a deliberate edit of this rule)" % sorted(extra_cols))
            uniq = set()
            for it in cons:
                t = [x[1].upper() if x[0] == "word" else x[1].lower() for x in it]
                if "UNIQUE" in t:
                    cs = split_args(it[t.index("UNIQUE"):])
                    uniq.add(tuple(x[0][1].lower() for x in cs))
            if ("dedup_key",) not in uniq:
                fail("TABLE", where, "UNIQUE (dedup_key) is missing: the consumer's idempotency key must be one row")
            if ("key", "seq") not in uniq:
                fail("TABLE", where, "UNIQUE (key, seq) is missing: per-key order needs distinct seq values")
            if not any("octet_length(payload::text)" in N(it) and "<=" in N(it) for it in cons):
                fail("TABLE", where, "no CHECK caps octet_length(payload::text)")
    if not found:
        fail("TABLE", "migrations", "no CREATE TABLE outbox.outbox")


def index_of(st):
    w = st.words()
    i = w.index("INDEX") + 1
    if w[i:i + 3] == ["IF", "NOT", "EXISTS"]:
        i += 3
    i += 1                                  # the index name
    if w[i] != "ON":
        raise ValueError("no ON")
    name, j = qname(st.toks, i + 1)
    cols = [N(c) for c in split_args(st.toks[j:])]
    pred = []
    for k, t in enumerate(st.toks):
        if t[0] == "word" and t[1].upper() == "WHERE":
            pred = st.toks[k + 1:]
    return name, cols, N(pred)


def rule_index(allsql):
    rules_run.add("INDEX")
    got = []
    for f, ok in allsql.items():
        for kind, st in ok:
            if kind == "CREATE INDEX":
                try:
                    got.append(index_of(st))
                except (ValueError, IndexError):
                    fail("INDEX", "%s:%d" % (f, st.line), "cannot read this CREATE INDEX")
    for want_cols, want_pred, why in ((["txid", "id"], "published_at is null and head and status='pending'", "the relay's poll over heads"),
                                      (["key", "seq"], "published_at is null", "the head-of-line test"),
                                      (["published_at"], "published_at is not null", "the cleanup's range")):
        if not any(n == "outbox.outbox" and c == want_cols and p == want_pred for n, c, p in got):
            fail("INDEX", "migrations", "missing a partial index on outbox.outbox (%s) WHERE %s: %s" % (", ".join(want_cols), want_pred, why))


def rule_one_head(allsql):
    ok_ = False
    for ok in allsql.values():
        for kind, st in ok:
            if kind == "CREATE INDEX" and "UNIQUE" in st.words()[:3]:
                try:
                    n, c, p = index_of(st)
                except (ValueError, IndexError):
                    continue
                if n == "outbox.outbox" and c == ["key"] and p == "head and published_at is null":
                    ok_ = True
    if not ok_:
        fail("INDEX", "migrations", "missing CREATE UNIQUE INDEX ... ON outbox.outbox (key) WHERE head AND published_at IS NULL: two heads of one key would publish it out of order")


def rule_vacuum(allsql):
    rules_run.add("VACUUM")
    opts = {}
    for f, ok in allsql.items():
        for kind, st in ok:
            if kind == "ALTER TABLE SET (":
                name, j = qname(st.toks, st.words().index("TABLE") + 1)
                if name == "outbox.outbox":
                    for it in split_args(st.toks[j:]):
                        t = N(it).split("=")
                        if len(t) == 2:
                            opts[t[0]] = t[1]
    try:
        sf = float(opts["autovacuum_vacuum_scale_factor"])
        if not sf <= 0.05:
            fail("VACUUM", "migrations", "autovacuum_vacuum_scale_factor %s is above 0.05: a churn table must vacuum at a small dead fraction" % sf)
    except (KeyError, ValueError):
        fail("VACUUM", "migrations", "ALTER TABLE outbox.outbox SET (autovacuum_vacuum_scale_factor = ...) is missing")
    for k in ("autovacuum_vacuum_threshold", "autovacuum_vacuum_cost_delay"):
        if k not in opts:
            fail("VACUUM", "migrations", "storage option %s is missing" % k)


def fn_body(st):
    for t in st.toks:
        if t[0] == "dollar":
            tag = re.match(r"\$[^$]*\$", t[1]).group(0)
            return S.tokenize(t[1][len(tag):-len(tag)])
    return []


def definer_pinned(allsql, fname):
    """True when the LAST definition of outbox.<fname> is SECURITY DEFINER, allowlisted (sqlclass.DEFINER_ALLOWED) and carries exactly
    SET search_path = pg_catalog, pg_temp, read structurally from word tokens (not from comments or strings)."""
    res = None
    for ok in allsql.values():
        for kind, st in ok:
            if kind == "CREATE FUNCTION":
                h = S.function_header(st)
                if h and h["name"] == "outbox." + fname:
                    res = h["definer"] and S.definer_refusal(h) is None and h["body_kind"] == "dollar"
    return bool(res)


def rule_guards(allsql):
    rules_run.add("GUARDS")
    fns, trig = {}, {}
    for f, ok in allsql.items():
        for kind, st in ok:
            w = st.words()
            if kind == "CREATE FUNCTION":
                name, _ = qname(st.toks, w.index("FUNCTION") + 1)
                fns[name] = (fn_body(st), "%s:%d" % (f, st.line))
            if kind == "CREATE TRIGGER":
                ev = [x for x in w if x in ("INSERT", "UPDATE", "DELETE")]
                on, _ = qname(st.toks, w.index("ON") + 1)
                fnn, _ = qname(st.toks, max(i for i, x in enumerate(w) if x in ("FUNCTION", "PROCEDURE")) + 1)
                row = any(a == "EACH" and b == "ROW" for a, b in zip(w, w[1:]))
                before = w[w.index("TRIGGER") + 2:w.index("TRIGGER") + 3] == ["BEFORE"]
                if len(ev) >= 1 and row and before:
                    trig[ev[0]] = (on, fnn)
    if not any(k == "REVOKE EXECUTE (definer)" and "guard_insert" in N(st.toks) for ok in allsql.values() for k, st in ok):
        fail("GUARDS", "migrations", "the migration must REVOKE EXECUTE ON FUNCTION outbox.guard_insert() FROM PUBLIC (a new function is PUBLIC-executable by default)")
    acl = [S.parse_function_acl(st) for ok in allsql.values() for k, st in ok if k.startswith("REVOKE EXECUTE") or k.startswith("GRANT EXECUTE")]
    for fn in ("outbox.lock_key", "outbox.try_lock_key"):
        if not any(a and a[0] == "REVOKE" and a[2] == fn and a[3] == ("text",) for a in acl):
            fail("GUARDS", "migrations", "the migrations must REVOKE EXECUTE ON FUNCTION %s(text) FROM PUBLIC: any role with USAGE on the schema could otherwise hold any key's lock" % fn)
        if not any(a and a[0] == "GRANT" and a[2] == fn and a[3] == ("text",) and a[4] == "app_outbox_relay" for a in acl):
            fail("GUARDS", "migrations", "the migrations must GRANT EXECUTE ON FUNCTION %s(text) TO app_outbox_relay (the mark's try-lock and the promote trigger run as the relay)" % fn)
    for helper, want in (("outbox.key_lock_id", "hashtextextended(k,0)"), ("outbox.lock_key", "pg_advisory_xact_lock(outbox.key_lock_id(k))"), ("outbox.try_lock_key", "pg_try_advisory_xact_lock(outbox.key_lock_id(k))")):
        if helper not in fns or want not in N(fns[helper][0]):
            fail("GUARDS", "migrations", "%s must be the one derivation of the key lock (%s)" % (helper, want))
    if "outbox.promote_head" not in fns:
        fail("GUARDS", "migrations", "function outbox.promote_head is not created (it moves `head` to the key's next row when a head is published)")
    else:
        pb = N(fns["outbox.promote_head"][0])
        if not pb.startswith("begin perform outbox.lock_key(new.key);") or "set head=true" not in pb or "n.published_at is null" not in pb or "order by n.seq limit 1" not in pb:
            fail("GUARDS", fns["outbox.promote_head"][1], "promote_head must take outbox.lock_key(NEW.key) FIRST and set head on the key's earliest unpublished row (order by seq limit 1)")
    if not any(k == "CREATE TRIGGER" and "AFTER" in st.words() and "UPDATE" in st.words() and "outbox.promote_head" in N(st.toks) for ok in allsql.values() for k, st in ok):
        fail("GUARDS", "migrations", "no AFTER UPDATE trigger executes outbox.promote_head")
    want = {"INSERT": "outbox.guard_insert", "UPDATE": "outbox.guard_update", "DELETE": "outbox.guard_delete"}
    for ev, fnn in want.items():
        t = trig.get(ev)
        if not t or t[0] != "outbox.outbox" or t[1] != fnn:
            fail("GUARDS", "migrations", "no BEFORE %s ... FOR EACH ROW trigger on outbox.outbox executing %s" % (ev, fnn))
        if fnn not in fns:
            fail("GUARDS", "migrations", "function %s is not created" % fnn)
    if "outbox.guard_insert" in fns:
        b, where = fns["outbox.guard_insert"]
        forced = set()
        for i in range(len(b) - 4):
            if b[i][1].upper() == "NEW" and b[i + 1][1] == "." and b[i + 3][1] == ":" and b[i + 4][1] == "=":
                forced.add(b[i + 2][1].lower())
        bt = N(b)
        if not definer_pinned(allsql, "guard_insert"):
            fail("GUARDS", where, "guard_insert must be the allowlisted SECURITY DEFINER function (sqlclass.DEFINER_ALLOWED) with exactly SET search_path = pg_catalog, pg_temp and a dollar-quoted body (the writer role cannot read the table)")
        if ("perform outbox.lock_key(new.key)" not in bt or "if new.seq<=(select max(o.seq)from outbox.outbox as o where o.key=new.key)then" not in bt
                or "raise exception" not in bt):
            fail("GUARDS", where, "guard_insert must take outbox.lock_key(NEW.key) and refuse a seq not above the key's maximum")
        if "current_setting('transaction_isolation')<>'read committed'" not in bt:
            fail("GUARDS", where, "guard_insert must refuse any isolation level but read committed (it reads max(seq) after the key lock wait)")
        need = {"txid", "created_at", "status", "attempts", "next_attempt_at", "last_error", "published_at", "head"}
        if forced != need:
            fail("GUARDS", where, "guard_insert must force exactly %s, forces %s" % (sorted(need), sorted(forced)))
    if "outbox.guard_update" in fns:
        b, where = fns["outbox.guard_update"]
        cmp_ = set()
        for i in range(len(b) - 8):
            if (b[i][1].upper() == "NEW" and b[i + 1][1] == "." and [x[1].upper() for x in b[i + 3:i + 6]] == ["IS", "DISTINCT", "FROM"]
                    and b[i + 6][1].upper() == "OLD" and b[i + 7][1] == "." and b[i + 8][1].lower() == b[i + 2][1].lower()):
                cmp_.add(b[i + 2][1].lower())
        immutable = {"id", "txid", "key", "seq", "topic", "event_type", "payload", "headers", "dedup_key", "created_at"}
        gb = N(b)
        if "pg_trigger_depth()<2" not in gb or "pg_has_role(current_user,'app_owner','member')" not in gb or "new.head is distinct from old.head" not in gb:
            fail("GUARDS", where, "guard_update must refuse a direct change of head (pg_trigger_depth() < 2 and not the table owner)")
        cmp_.discard("head")
        if cmp_ != immutable:
            fail("GUARDS", where, "guard_update must compare exactly the immutable columns %s; compares %s" % (sorted(immutable), sorted(cmp_)))
    if "outbox.guard_delete" in fns:
        b, where = fns["outbox.guard_delete"]
        t = N(b)
        if "old.published_at is null" not in t or "raise exception" not in t:
            fail("GUARDS", where, "guard_delete must RAISE for a row with OLD.published_at IS NULL")


# ---- privilege matrix ---------------------------------------------------------------------------------------------
def parse_grant(st):
    """-> dict or None. GRANT/REVOKE and ALTER DEFAULT PRIVILEGES [FOR ROLE r] [IN SCHEMA s] GRANT/REVOKE."""
    w = st.words()
    d = {"for": None, "schema": None, "default": False}
    i = 0
    if w[:3] == ["ALTER", "DEFAULT", "PRIVILEGES"]:
        i = 3
        d["default"] = True
        while i < len(w) and w[i] not in ("GRANT", "REVOKE"):
            if w[i:i + 2] == ["FOR", "ROLE"]:
                d["for"] = st.toks[i + 2][1].lower()
                i += 3
            elif w[i:i + 2] == ["IN", "SCHEMA"]:
                d["schema"] = st.toks[i + 2][1].lower()
                i += 3
            else:
                i += 1
    if i >= len(w) or w[i] not in ("GRANT", "REVOKE"):
        return None
    d["verb"] = w[i]
    i += 1
    privs = []
    while i < len(w) and w[i] != "ON":
        t = st.toks[i]
        if t[0] == "word" and t[1].upper() not in ("PRIVILEGES", "GRANT", "OPTION", "FOR"):
            privs.append(t[1].upper())
        i += 1
    d["privs"] = set(privs)
    i += 1
    on = []
    while i < len(w) and w[i] not in ("TO", "FROM"):
        on.append(st.toks[i][1].lower() if st.toks[i][0] in ("word", "qident") else st.toks[i][1])
        i += 1
    d["on"] = " ".join(on).replace(" . ", ".")
    i += 1
    grantees = []
    while i < len(st.toks):
        t = st.toks[i]
        if t[0] == "word" and t[1].upper() in ("WITH", "GRANTED", "CASCADE", "RESTRICT"):
            break
        if t[0] in ("word", "qident"):
            grantees.append(t[1].lower())
        i += 1
    d["to"] = set(grantees)
    return d


def strip_psql(text):
    """psql meta-commands are not SQL: a line that starts with a backslash is dropped, except \\gexec / \\gset, which end
    the statement before them (replaced by a semicolon), as psql does."""
    out = []
    for ln in text.split("\n"):
        t = ln.strip()
        if t.startswith("\\"):
            out.append(";" if t.split()[0] in ("\\gexec", "\\gset") else "")
        else:
            out.append(re.sub(r"\s\\(gexec|gset)\s*$", ";", ln))
    return "\n".join(out)


def sql_statements(path, rule):
    try:
        return S.split_statements(S.tokenize(strip_psql(read(path))))
    except S.SqlError as e:
        fail(rule, rel(path), "cannot parse: %s" % e)
        return []


def rule_roles():
    rules_run.add("ROLES")
    path = os.path.join(OB, "bootstrap", "outbox-roles.sql")
    defaults, usage, public_revoked, relay_attrs = {}, {}, False, None
    for st in sql_statements(path, "ROLES"):
        w = st.words()
        g = parse_grant(st)
        if g:
            if g["default"] and g["verb"] == "GRANT" and g["schema"] == "outbox" and g["on"] == "tables":
                for to in g["to"]:
                    defaults.setdefault((g["for"], to), set()).update(g["privs"])
            elif g["verb"] == "GRANT" and g["on"] == "schema outbox":
                for to in g["to"]:
                    usage.setdefault(to, set()).update(g["privs"])
            elif g["verb"] == "REVOKE" and g["on"] == "schema outbox" and "public" in g["to"] and "ALL" in g["privs"]:
                public_revoked = True
            elif g["verb"] == "REVOKE" and g["default"] and g["on"] == "functions":
                fail("ROLES", "%s:%d" % (rel(path), st.line), "a schema-level default REVOKE of EXECUTE has no effect (the global default still grants PUBLIC): revoke on the function in its migration")
            elif g["verb"] == "GRANT" and not g["default"] and g["on"].startswith("database"):
                pass
            elif not g["default"] and g["on"].startswith("function pg_catalog.pg_") and "advisory" in g["on"]:
                pass                                      # judged exactly below, from the statements' own tokens
            else:
                fail("ROLES", "%s:%d" % (rel(path), st.line), "unexpected %s on %s" % (g["verb"], g["on"]))
        if w[:2] == ["ALTER", "ROLE"] and st.toks[2][1].lower() == "app_outbox_relay" and (len(w) < 4 or w[3] != "SET") and relay_attrs is None:
            relay_attrs = [x for x in w[3:] if x.isalpha()]
    # the built-in advisory lock functions: every one that TAKES a lock revoked from PUBLIC (both signatures), executable only by the relay and the migrator
    # (the per-key locks are advisory locks; any role that can run the built-ins can hold any key's lock around the outbox.lock_key wrapper)
    want_fns = {(n, t) for n in ("pg_advisory_lock", "pg_advisory_lock_shared", "pg_advisory_xact_lock", "pg_advisory_xact_lock_shared", "pg_try_advisory_lock",
                                  "pg_try_advisory_lock_shared", "pg_try_advisory_xact_lock", "pg_try_advisory_xact_lock_shared") for t in (("bigint",), ("integer", "integer"))}
    revoked, granted = set(), {}
    for st in sql_statements(path, "ROLES"):
        a = S.parse_function_acl(st)
        if a and a[2].startswith("pg_catalog.") and a[2][len("pg_catalog."):].find("advisory") >= 0:
            fn = (a[2][len("pg_catalog."):], a[3])
            if a[0] == "REVOKE":
                revoked.add(fn)
            else:
                granted.setdefault(a[4], set()).add(fn)
    if revoked != want_fns:
        fail("ROLES", rel(path), "outbox-roles.sql must REVOKE EXECUTE FROM PUBLIC on all 16 built-in advisory lock functions (both signatures): missing %s" % sorted(want_fns - revoked)[:3])
    base = {("pg_advisory_xact_lock", ("bigint",)), ("pg_try_advisory_xact_lock", ("bigint",))}
    if granted != {"app_outbox_relay": base, "app_migrator": base | {("pg_advisory_lock", ("bigint",))}}:
        fail("ROLES", rel(path), "the built-in advisory lock functions must be granted to exactly the relay (xact lock, try xact lock) and the migrator (those and pg_advisory_lock), found %s" % {k: sorted(v) for k, v in granted.items()})
    for role in ("app_migrator", "app_owner"):
        for grantee, want in (("app_rw", {"INSERT"}), ("app_outbox_relay", {"SELECT", "UPDATE", "DELETE"}), ("app_backup", {"SELECT"})):
            got = defaults.get((role, grantee), set())
            if got != want:
                fail("ROLES", rel(path), "default privileges of tables created by %s for %s must be exactly %s, found %s" % (role, grantee, sorted(want), sorted(got)))
        others = {k[1] for k in defaults if k[0] == role} - {"app_rw", "app_outbox_relay", "app_backup"}
        if others:
            fail("ROLES", rel(path), "default privileges also reach %s: only the writer, the relay and backup may" % sorted(others))
    if not public_revoked:
        fail("ROLES", rel(path), "REVOKE ALL ON SCHEMA outbox FROM PUBLIC is missing")
    for r in ("app_rw", "app_outbox_relay", "app_backup"):
        if "USAGE" not in usage.get(r, set()):
            fail("ROLES", rel(path), "%s has no USAGE on schema outbox" % r)
    for r, p in usage.items():
        if r not in ("app_migrator", "app_rw", "app_outbox_relay", "app_backup"):
            fail("ROLES", rel(path), "%s is granted on schema outbox" % r)
        if "CREATE" in p and r != "app_migrator":
            fail("ROLES", rel(path), "only app_migrator may CREATE in schema outbox, not %s" % r)
    if relay_attrs is None:
        fail("ROLES", rel(path), "ALTER ROLE app_outbox_relay ... (attributes) is missing")
    else:
        need = {"LOGIN", "NOSUPERUSER", "NOCREATEDB", "NOCREATEROLE", "NOREPLICATION", "NOBYPASSRLS"}
        have = set(relay_attrs) - {"CONNECTION", "LIMIT"}
        if have != need:
            fail("ROLES", rel(path), "the relay role must be exactly %s (+ a connection limit), found %s" % (sorted(need), sorted(have)))


def rule_aclcheck():
    rules_run.add("ACLCHECK")
    path = os.path.join(OB, "bootstrap", "outbox-acl-check.sql")
    if not os.path.isfile(path):
        fail("ACLCHECK", rel(path), "outbox-acl-check.sql is missing: nothing notices a bootstrap that was not applied or a later GRANT that reopens a lock function")
        return
    code = "\n".join(l for l in read(path).splitlines() if not l.lstrip().startswith("--"))
    for label, pat in (
        ("the lock-taking functions must be read from pg_catalog by the name pattern '^pg_(try_)?advisory_(xact_)?lock(_shared)?$' (every overload, never a hand list)",
         r"n\.nspname = 'pg_catalog'\s+AND\s+p\.proname ~ '\^pg_\(try_\)\?advisory_\(xact_\)\?lock\(_shared\)\?\$'"),
        ("the verdict must be has_function_privilege(role, function, 'EXECUTE') (it follows inheritance and PUBLIC)", r"has_function_privilege\(\s*w\.oid,\s*f\.oid,\s*'EXECUTE'\s*\)"),
        ("the roles must be every non-superuser, non-pg_ role that can log in with CONNECT, or be reached by SET ROLE from such a role (pg_has_role(login, role, 'SET')), or has DELETE,TRUNCATE or column-level INSERT,UPDATE on a table of the outbox schema (not only table-level writers)",
         r"NOT r\.rolsuper AND r\.rolname !~ '\^pg_'(?s:.*)u\.rolcanlogin AND NOT u\.rolsuper AND has_database_privilege\(\s*u\.oid,\s*current_database\(\),\s*'CONNECT'\s*\)(?s:.*)u\.oid = r\.oid OR pg_has_role\(\s*u\.oid,\s*r\.oid,\s*'SET'\s*\)(?s:.*)nspname = 'outbox'(?s:.*)has_table_privilege\(\s*r\.oid,\s*c\.oid,\s*'DELETE,TRUNCATE'\s*\)\s+OR\s+has_any_column_privilege\(\s*r\.oid,\s*c\.oid,\s*'INSERT,UPDATE'\s*\)"),
        ("an unmatched or null ACL must default through acldefault('f', owner)", r"coalesce\(p\.proacl,\s*acldefault\('f',\s*p\.proowner\)\)"),
        ("it must fail when it matched fewer than 16 functions", r"count\(\*\) FROM fns\) >= 16"),
        ("it must fail when it found no role", r"count\(\*\) FROM roles\) >= 1"),
        ("only a positive `passed` may end the script with success (\\if :passed ... \\quit)", r"\\if :passed\s*\n(?:\\echo[^\n]*\n)+\\quit\s*\n\\endif"),
    ):
        if not re.search(pat, code):
            fail("ACLCHECK", rel(path), label)
    if not re.search(r"RAISE EXCEPTION[^;]*;\s*END \$obx\$;\s*$", code):
        fail("ACLCHECK", rel(path), "the script must END in a failing statement (DO ... RAISE EXCEPTION) so that every path but `passed` exits non-zero")
    sigs = set(re.findall(r"'(pg_(?:try_)?advisory_[a-z_]*\([a-z, ]*\))'", code))
    base = {"pg_advisory_xact_lock(bigint)", "pg_try_advisory_xact_lock(bigint)"}
    if sigs != base | {"pg_advisory_lock(bigint)"}:
        fail("ACLCHECK", rel(path), "the signature literals it allows must be exactly the three outbox-roles.sql grants (relay: xact lock and try xact lock; migrator: those and pg_advisory_lock), found %s" % sorted(sigs))
    if "(allowed by design)" not in code:
        fail("ACLCHECK", rel(path), "the roles the design requires to hold functions must be printed as `(allowed by design)`, never skipped silently")
    if not re.search(r"rolname\s*=\s*:'relay_role'\s+AND\s+f\.sig IN \('pg_advisory_xact_lock\(bigint\)', 'pg_try_advisory_xact_lock\(bigint\)'\)", code):
        fail("ACLCHECK", rel(path), "the relay must be allowed exactly pg_advisory_xact_lock(bigint) and pg_try_advisory_xact_lock(bigint)")
    if "outbox-acl-check.sql" not in read(os.path.join(OB, "README.md")):
        fail("ACLCHECK", rel(os.path.join(OB, "README.md")), "the README must tell an operator to run outbox/bootstrap/outbox-acl-check.sql")
    if "def the_acl_check_passes_after_the_bootstrap" not in read(os.path.join(OB, "relay", "live_test.py")):
        fail("ACLCHECK", rel(os.path.join(OB, "relay", "live_test.py")), "no live case runs outbox-acl-check.sql against a server (bootstrap applied, skipped, a later GRANT, a membership)")


def rule_ledger():
    rules_run.add("LEDGER")
    path = os.path.join(OB, "bootstrap", "15-ledger.sql")
    table_grants, fn_exec, owner_ok, definer, pinned = {}, {}, False, False, False
    for st in sql_statements(path, "LEDGER"):
        w = st.words()
        g = parse_grant(st)
        if g and g["verb"] == "GRANT" and "app_meta" in g["on"]:
            if g["on"].startswith("schema"):
                if g["privs"] - {"USAGE"}:
                    fail("LEDGER", "%s:%d" % (rel(path), st.line), "app_meta schema grants may only be USAGE, found %s" % sorted(g["privs"]))
            elif g["on"].startswith("function"):
                for t in g["to"]:
                    fn_exec.setdefault(t, set()).update(g["privs"])
            else:
                for t in g["to"]:
                    table_grants.setdefault(t, set()).update(g["privs"])
        if w[:1] == ["CREATE"]:
            h = S.function_header(st)
            if h and h["name"] == "app_meta.record_migration":
                definer = h["definer"] and h["body_kind"] == "dollar"
                pinned = len(h["sets"]) == 1 and [x.lower() for x in h["sets"][0]] == ["set", "search_path", "=", "pg_catalog", ",", "pg_temp"]
        if w[:2] == ["ALTER", "TABLE"] and "OWNER" in w and "app_ledger" in [x[1].lower() for x in st.toks] and "schema_migrations" in [x[1].lower() for x in st.toks]:
            owner_ok = True
    for r, p in table_grants.items():
        if p - {"SELECT"} or r not in ("app_migrator", "app_backup"):
            fail("LEDGER", rel(path), "%s may hold only SELECT on app_meta.schema_migrations (and only app_migrator, app_backup), found %s" % (r, sorted(p)))
    if "app_migrator" not in table_grants:
        fail("LEDGER", rel(path), "app_migrator cannot read the ledger")
    if fn_exec != {"app_migrator": {"EXECUTE"}}:
        fail("LEDGER", rel(path), "EXECUTE on record_migration must go to app_migrator only")
    if not owner_ok:
        fail("LEDGER", rel(path), "app_meta.schema_migrations is not owned by app_ledger")
    if not definer:
        fail("LEDGER", rel(path), "record_migration must be SECURITY DEFINER (the migrator has no INSERT of its own)")
    if not pinned:
        fail("LEDGER", rel(path), "record_migration must pin SET search_path = pg_catalog, pg_temp")


# ---- relay ---------------------------------------------------------------------------------------------------------
def relay_ast():
    path = os.path.join(OB, "relay", "relay.py")
    try:
        return path, ast.parse(read(path))
    except SyntaxError as e:
        fail("RELAY-SQL", "%s:%s" % (rel(path), e.lineno), "relay.py does not parse")
        return path, None


def sql_consts(tree):
    out = {}
    for n in tree.body:
        if isinstance(n, ast.Assign) and len(n.targets) == 1 and isinstance(n.targets[0], ast.Name) and n.targets[0].id.endswith("_SQL"):
            if isinstance(n.value, ast.Constant) and isinstance(n.value.value, str):
                out[n.targets[0].id] = (n.value.value, n.lineno)
    return out


def sql_toks(text):
    """tokens of one statement without its trailing semicolon"""
    toks = S.tokenize(text)
    while toks and toks[-1][0] == "punct" and toks[-1][1] == ";":
        toks.pop()
    return toks


def conjuncts(toks):
    return [N(p) for p in S.split_top(toks, "AND")]


def inner_parens(toks):
    depth, out = 0, []
    for t in toks:
        if t[0] == "punct" and t[1] == "(":
            depth += 1
            if depth == 1:
                continue
        elif t[0] == "punct" and t[1] == ")":
            depth -= 1
            if depth == 0:
                return out
        if depth >= 1:
            out.append(t)
    return out


def rule_relay_sql():
    rules_run.add("RELAY-SQL")
    path, tree = relay_ast()
    if tree is None:
        return
    c = sql_consts(tree)
    for k in ("CLAIM_SQL", "LOCK_SQL", "MARK_SQL", "FAIL_SQL", "CLEANUP_SQL", "STATS_SQL", "HEADLESS_SQL"):
        if k not in c:
            fail("RELAY-SQL", rel(path), "the relay has no module-level %s string" % k)
    if "CLAIM_SQL" in c:
        text, ln = c["CLAIM_SQL"]
        where = "%s:%d" % (rel(path), ln)
        cl = S.top_clauses(sql_toks(text))
        w = conjuncts(cl.get("WHERE", []))
        for need in ("o.published_at is null", "o.head", "o.status='pending'", "o.next_attempt_at<=now()", "o.txid<pg_snapshot_xmin(pg_current_snapshot())"):
            if need not in w:
                fail("RELAY-SQL", where, "the claim lacks the WHERE conjunct %s" % need)
        if "WITH" in cl or N(cl.get("FROM", [])) != "outbox.outbox as o":
            fail("RELAY-SQL", where, "the claim must read the table directly (FROM outbox.outbox AS o, no CTE or join: a walk over keys makes it O(keys)); found FROM %r" % N(cl.get("FROM", [])))
        if N(cl.get("ORDER", [])) != "by o.txid,o.id":
            fail("RELAY-SQL", where, "the claim must ORDER BY o.txid, o.id (found %r)" % N(cl.get("ORDER", [])))
        if "LIMIT" not in cl:
            fail("RELAY-SQL", where, "the claim has no LIMIT: the batch is unbounded")
        if N(cl.get("FOR", [])) != "update of o skip locked":
            fail("RELAY-SQL", where, "the claim must end FOR UPDATE OF o SKIP LOCKED (found %r)" % N(cl.get("FOR", [])))
    if "LOCK_SQL" in c:
        lcl = S.top_clauses(sql_toks(c["LOCK_SQL"][0]))
        where = "%s:%d" % (rel(path), c["LOCK_SQL"][1])
        # the batch rows are read FIRST (a MATERIALIZED CTE: the planner may not fold the lock into the scan and try it on rows outside the batch),
        # in key order, and only then is each key's lock tried; the outer query reads nothing but that CTE
        want_cte = N(sql_toks("b AS MATERIALIZED (SELECT o.id, o.key FROM outbox.outbox AS o WHERE o.id = ANY(ARRAY[{ids}]::bigint[]) ORDER BY o.key, o.id)"))
        if N(lcl.get("WITH", [])) != want_cte:
            fail("RELAY-SQL", where, "LOCK_SQL must first read the batch rows in a MATERIALIZED CTE ordered by key (WITH %s): a lock tried inside the scan can be evaluated on rows outside the batch and held until commit" % want_cte)
        if N(lcl.get("FROM", [])) != "b" or conjuncts(lcl.get("WHERE", [])) != ["outbox.try_lock_key(b.key)"] or N(lcl.get("SELECT", [])) != "b.id":
            fail("RELAY-SQL", where, "LOCK_SQL must SELECT b.id FROM b WHERE outbox.try_lock_key(b.key): the mark may only touch keys whose lock the relay holds")
    if "HEADLESS_SQL" in c and "not bool_or(u.head)" not in N(sql_toks(c["HEADLESS_SQL"][0])):
        fail("RELAY-SQL", "%s:%d" % (rel(path), c["HEADLESS_SQL"][1]), "HEADLESS_SQL must find keys whose unpublished rows have no head (HAVING NOT bool_or(head))")
    for name, allowed in (("MARK_SQL", {"published_at"}), ("FAIL_SQL", {"attempts", "last_error", "next_attempt_at", "status"})):
        if name in c:
            text, ln = c[name]
            cl = S.top_clauses(sql_toks(text))
            where = "%s:%d" % (rel(path), ln)
            sets = {N(p).split("=")[0] for p in S.split_top(cl.get("SET", []), ",")}
            if sets != allowed:
                fail("RELAY-SQL", where, "%s may set exactly %s, sets %s" % (name, sorted(allowed), sorted(sets)))
            if "published_at is null" not in conjuncts(cl.get("WHERE", [])):
                fail("RELAY-SQL", where, "%s must guard published_at IS NULL: it must never touch a published row" % name)
    if "CLEANUP_SQL" in c:
        text, ln = c["CLEANUP_SQL"]
        where = "%s:%d" % (rel(path), ln)
        toks = sql_toks(text)
        cl = S.top_clauses(toks)
        if not toks or toks[0][1].upper() != "DELETE":
            fail("RELAY-SQL", where, "the cleanup is not a DELETE")
        parts = S.split_top(cl.get("WHERE", []), "AND")
        if "published_at is not null" not in [N(p) for p in parts]:
            fail("RELAY-SQL", where, "the cleanup's own WHERE lacks `published_at IS NOT NULL`: it could delete an unpublished row")
        sub = [p for p in parts if N(p).startswith("id in")]
        if len(sub) != 1:
            fail("RELAY-SQL", where, "the cleanup must select the ids to delete in one IN (subselect)")
        else:
            ic = S.top_clauses(inner_parens(sub[0]))
            iw = conjuncts(ic.get("WHERE", []))
            if "d.published_at is not null" not in iw or not any(x.startswith("d.published_at<now()") for x in iw):
                fail("RELAY-SQL", where, "the cleanup's subselect must hold `published_at IS NOT NULL` and an age bound on published_at")
            if "LIMIT" not in ic:
                fail("RELAY-SQL", where, "the cleanup's subselect has no LIMIT: it would delete without a bound")
            if N(ic.get("FOR", [])) != "update skip locked":
                fail("RELAY-SQL", where, "the cleanup's subselect must be FOR UPDATE SKIP LOCKED")


def has_call(node, attr):
    return any(isinstance(x, ast.Call) and isinstance(x.func, ast.Attribute) and x.func.attr == attr for x in ast.walk(node))


def rule_relay_flow():
    rules_run.add("RELAY-FLOW")
    path, tree = relay_ast()
    if tree is None:
        return
    cyc = None
    for n in ast.walk(tree):
        if isinstance(n, ast.ClassDef) and n.name == "Relay":
            for f in n.body:
                if isinstance(f, ast.FunctionDef) and f.name == "cycle":
                    cyc = f
    if cyc is None:
        fail("RELAY-FLOW", rel(path), "Relay.cycle is missing")
        return
    calls = {"publish": [], "finish": []}
    for n in ast.walk(cyc):
        if isinstance(n, ast.Call) and isinstance(n.func, ast.Attribute) and n.func.attr in calls:
            calls[n.func.attr].append(n.lineno)
    where = "%s:%d" % (rel(path), cyc.lineno)
    if len(calls["publish"]) != 1:
        fail("RELAY-FLOW", where, "Relay.cycle must publish through exactly one sink.publish call, found %d" % len(calls["publish"]))
    if len(calls["finish"]) != 1:
        fail("RELAY-FLOW", where, "Relay.cycle must mark through exactly one store.finish call (found %d): a second mark path is how a row gets marked before its ack" % len(calls["finish"]))
    elif calls["publish"] and calls["finish"][0] <= max(calls["publish"]):
        fail("RELAY-FLOW", where, "store.finish (the mark) comes before sink.publish: a crash between them LOSES the event")
    pgfin = None
    for n in ast.walk(tree):
        if isinstance(n, ast.ClassDef) and n.name == "PgStore":
            for f in n.body:
                if isinstance(f, ast.FunctionDef) and f.name == "finish":
                    pgfin = f
    if pgfin is None:
        fail("RELAY-FLOW", rel(path), "PgStore.finish is missing")
    else:
        pos = {}
        for x in ast.walk(pgfin):
            if isinstance(x, ast.Name) and x.id in ("LOCK_SQL", "MARK_SQL"):
                pos.setdefault(x.id, x.lineno)
        if "LOCK_SQL" not in pos or "MARK_SQL" not in pos or pos["LOCK_SQL"] > pos["MARK_SQL"]:
            fail("RELAY-FLOW", "%s:%d" % (rel(path), pgfin.lineno), "PgStore.finish must take the key locks (LOCK_SQL) before the mark (MARK_SQL) and mark only the ids it got")
        # the key locks are held from the mark to the commit and no longer: a key lock taken anywhere else (at claim time) is held across the sink
        # calls and blocks the key's writers for as long as the sink takes (their lock_timeout is 2 s)
        inside = {id(x) for x in ast.walk(pgfin)}
        stray = [x.lineno for x in ast.walk(tree) if isinstance(x, ast.Name) and x.id == "LOCK_SQL" and isinstance(x.ctx, ast.Load) and id(x) not in inside]
        if stray:
            fail("RELAY-FLOW", "%s:%d" % (rel(path), stray[0]), "LOCK_SQL is used outside PgStore.finish: the key locks must be taken at the mark, never at claim time (they would be held across the sink calls)")
    tries = [n for n in ast.walk(cyc) if isinstance(n, ast.Try)]
    guarded = [t for t in tries if any(h.type is not None and isinstance(h.type, ast.Name) and h.type.id == "BaseException" and has_call(h, "rollback") for h in t.handlers)]
    if not guarded:
        fail("RELAY-FLOW", where, "Relay.cycle must roll back on BaseException (a killed or interrupted relay must release its locks)")
    elif not any(any(has_call(b, "finish") for b in t.body) and any(has_call(b, "publish") for b in t.body) for t in guarded):
        fail("RELAY-FLOW", where, "the publish and the mark must both sit inside the try that rolls back")


def rule_client():
    rules_run.add("CLIENT")
    path = os.path.join(OB, "CLIENT.md")
    text = read(path)
    good, problems = False, []
    for b in re.findall(r"```sql\n(.*?)```", text, re.S):
        try:
            sts = S.split_statements(S.tokenize(b))
        except S.SqlError:
            continue
        heads = [s.words()[0] if s.words() else "" for s in sts]
        if "BEGIN" not in heads or "COMMIT" not in heads:
            continue
        lo, hi = heads.index("BEGIN"), len(heads) - 1 - heads[::-1].index("COMMIT")
        body = sts[lo + 1:hi]
        outbox = [s for s in body if s.words()[:2] == ["INSERT", "INTO"] and qname(s.toks, 2)[0] == "outbox.outbox"]
        business = [s for s in body if s.words()[0] in ("INSERT", "UPDATE", "DELETE") and s not in outbox]
        if outbox and business:
            good = True
            for s in outbox:
                bad = {N(c) for c in split_args(s.toks[3:])} & {"published_at", "status", "txid", "attempts", "created_at", "next_attempt_at", "last_error", "id"}
                if bad:
                    problems.append("the example INSERT sets bookkeeping columns %s" % sorted(bad))
    if not good:
        fail("CLIENT", rel(path), "no example transaction holds BOTH a business write and INSERT INTO outbox.outbox between BEGIN and COMMIT")
    for p in problems:
        fail("CLIENT", rel(path), p)


def rule_compose():
    rules_run.add("COMPOSE")
    path = os.path.join(dbdir, "compose.outbox.yml")
    try:
        d = yaml.safe_load(read(path))
    except yaml.YAMLError as e:
        fail("COMPOSE", rel(path), "not YAML: %s" % e)
        return
    if not isinstance(d, dict) or set(d) - {"services", "secrets"}:
        fail("COMPOSE", rel(path), "only `services` and `secrets` may appear at the top level")
        return
    sv = d.get("services") or {}
    if set(sv) != {"db"}:
        fail("COMPOSE", rel(path), "the overlay may only extend the `db` service")
        return
    db = sv["db"]
    if set(db) - {"secrets", "volumes"}:
        fail("COMPOSE", rel(path), "the db service may only gain `secrets` and `volumes`, found %s" % sorted(set(db) - {"secrets", "volumes"}))
    if db.get("secrets") != ["db_outbox_relay_password"]:
        fail("COMPOSE", rel(path), "the db service must gain exactly the secret db_outbox_relay_password")
    want = sorted(["./outbox/bootstrap:/bootstrap-outbox:ro", "./outbox/bootstrap/15-ledger.sql:/docker-entrypoint-initdb.d/15-ledger.sql:ro", "./outbox/bootstrap/16-outbox-roles.sh:/docker-entrypoint-initdb.d/16-outbox-roles.sh:ro"])
    if sorted(db.get("volumes") or []) != want:
        fail("COMPOSE", rel(path), "volumes must be exactly the three read-only outbox bootstrap mounts, found %s" % sorted(db.get("volumes") or []))
    sec = (d.get("secrets") or {}).get("db_outbox_relay_password")
    if not isinstance(sec, dict) or sec != {"file": "${DB_SECRETS_DIR:-./secrets}/db_outbox_relay_password"}:
        fail("COMPOSE", rel(path), "the secret must be a file under ${DB_SECRETS_DIR:-./secrets}")
    if not os.path.exists(os.path.join(dbdir, "secrets", "db_outbox_relay_password.example")):
        fail("COMPOSE", rel(path), "secrets/db_outbox_relay_password.example (the tracked placeholder) is missing")


PROMQL_WORDS = set("""and or unless by without on ignoring group_left group_right bool offset sum min max avg count rate irate increase
absent absent_over_time time vector scalar abs ceil floor round clamp clamp_min clamp_max delta deriv histogram_quantile label_replace
label_join sort sort_desc topk bottomk quantile stddev stdvar changes resets predict_linear avg_over_time max_over_time min_over_time
sum_over_time count_over_time last_over_time humanize inf nan""".split())


def metrics_in(expr):
    """metric names an expression reads: bare words that are not PromQL keywords or functions, outside {...} selectors and
    outside the label lists of on(...), ignoring(...), by(...), without(...), group_left(...), group_right(...)"""
    toks = S.tokenize(re.sub(r"\[[^\]]*\]", "", expr))
    out, depth, i = set(), 0, 0
    while i < len(toks):
        t = toks[i]
        nxt = toks[i + 1][1] if i + 1 < len(toks) else ""
        if t[0] == "punct" and t[1] == "{":
            depth += 1
        elif t[0] == "punct" and t[1] == "}":
            depth -= 1
        elif t[0] == "word" and t[1].lower() in ("on", "ignoring", "by", "without", "group_left", "group_right") and nxt == "(":
            d = 0
            i += 1                                   # past the keyword, onto its "("
            while i < len(toks):
                d += (toks[i][1] == "(") - (toks[i][1] == ")")
                i += 1
                if d == 0:
                    break
            continue
        elif t[0] == "word" and depth == 0 and t[1].lower() not in PROMQL_WORDS and nxt != "(":
            out.add(t[1])
        i += 1
    return out


def names_of(path):
    out = set()
    for ln in read(path).splitlines():
        ln = ln.split("#")[0].strip()
        if ln:
            out.add(ln.split()[0])
    return out


def rule_obs():
    rules_run.add("OBS")
    obs = os.path.join(OB, "observability")
    ap = os.path.join(dbdir, "observability", "alerts")  # the unit's own alerts directory: scripts/module-rules-test.sh runs promtool on every pair there
    rp, tp = os.path.join(ap, "outbox.rules.yml"), os.path.join(ap, "outbox.rules.test.yml")
    try:
        rules = yaml.safe_load(read(rp))
        tests = yaml.safe_load(read(tp))
    except yaml.YAMLError as e:
        fail("OBS", rel(obs), "not YAML: %s" % e)
        return
    runbook = read(os.path.join(obs, "RUNBOOK.md"))
    anchors = {re.sub(r"[^a-z0-9 -]", "", h.lower()).replace(" ", "-") for h in re.findall(r"^#{1,3} +(.+?) *$", runbook, re.M)}
    req = names_of(os.path.join(obs, "required-metrics.txt"))
    base = names_of(os.path.join(dbdir, "observability", "required-metrics.txt")) | names_of(os.path.join(dbdir, "observability", "external-metrics.txt"))
    alerts = {}
    for g in (rules or {}).get("groups", []) or []:
        for r in g.get("rules", []) or []:
            if "alert" in r:
                alerts[r["alert"]] = r
    if not alerts:
        fail("OBS", rel(rp), "no alerts")
    used = set()
    for name, r in alerts.items():
        where = "%s %s" % (rel(rp), name)
        if (r.get("labels") or {}).get("severity") not in ("warning", "critical", "page"):
            fail("OBS", where, "severity must be warning, critical or page")
        ann = r.get("annotations") or {}
        for k in ("summary", "description", "runbook"):
            if not ann.get(k):
                fail("OBS", where, "annotation %s is missing" % k)
        rb = str(ann.get("runbook", ""))
        if "#" not in rb or rb.split("#", 1)[1] not in anchors:
            fail("OBS", where, "runbook anchor %r is not a heading of observability/RUNBOOK.md" % rb)
        for m in metrics_in(str(r.get("expr", ""))):
            used.add(m)
            if m not in req and m not in base:
                fail("OBS", where, "the expression uses %s, which no required-metrics file lists" % m)
    for m in sorted(req - used):
        fail("OBS", rel(os.path.join(obs, "required-metrics.txt")), "%s is required but no outbox alert uses it" % m)
    firing, quiet = {}, {}
    for t in (tests or {}).get("tests", []) or []:
        for c in t.get("alert_rule_test", []) or []:
            an = c.get("alertname")
            if "exp_alerts" not in c or not isinstance(c["exp_alerts"], list):
                fail("OBS", rel(tp), "a case for %s at %s has an omitted, bare or null exp_alerts: undeclared (use [] for quiet)" % (an, c.get("eval_time")))
                continue
            for e_ in c["exp_alerts"]:   # a firing entry carries the rule's own severity, else it cannot match what the rule raises
                sv_ = ((e_ or {}).get("exp_labels") or {}).get("severity") if isinstance(e_, dict) else None
                if an not in alerts:
                    fail("OBS", rel(tp), "exp_alerts names an alert with no rule: %s" % an)
                elif sv_ != (alerts[an].get("labels") or {}).get("severity"):
                    fail("OBS", rel(tp), "a firing exp_alerts entry of %s has exp_labels severity %r, the rule's is %r" % (an, sv_, (alerts[an].get("labels") or {}).get("severity")))
            tgt = firing if c["exp_alerts"] else quiet
            tgt[an] = tgt.get(an, 0) + 1
    for name in alerts:
        if not firing.get(name):
            fail("OBS", rel(tp), "alert %s has no FIRING case" % name)
        if not quiet.get(name):
            fail("OBS", rel(tp), "alert %s has no QUIET case (exp_alerts: [])" % name)
    for an in sorted((set(firing) | set(quiet)) - set(alerts)):
        fail("OBS", rel(tp), "a case names alert %s, which the rules do not define" % an)


FORBIDDEN = ("non-decreasing (txid", "monotone (txid", "never appear behind", "can never sort behind", "can never appear behind")
# the POSITIVE statements each document must carry (lower-cased, whitespace-normalised): the real pin of this rule
REQUIRED = {
    "README.md": ("publish order across rows is not monotone", "must not keep a txid or id high-water mark"),
    "CLIENT.md": ("no high-water mark", "de-duplication by last-applied"),
    os.path.join("relay", "relay.py"): ("non-monotone", "keep no txid or id high-water mark", "deduplicate by `dedup_key`"),
    os.path.join("migrations", "0001_outbox.sql"): ("publish order is not monotone",),
}


def rule_claims():
    """DRIFT GUARD, labelled as such: it rejects a few known false phrasings and REQUIRES the true sentences in each document. A
    reworded false promise ("always in order of txid", a table that lists the order as guaranteed) is NOT caught by the blocklist; the
    behaviour is proven by the live cases publish_order_is_not_monotone_in_txid_head_of_line and the per-key and commit-order cases."""
    rules_run.add("CLAIMS")
    for f in REQUIRED:
        t = re.sub(r"\s+", " ", read(os.path.join(OB, f)).replace("\n--", "\n").replace("\n#", "\n")).lower()
        for ph in FORBIDDEN:
            if ph in t:
                fail("CLAIMS", rel(os.path.join(OB, f)), "promises a monotone publish order (%r): head-of-line and retries make it false" % ph)
        for ph in REQUIRED[f]:
            if ph not in t:
                fail("CLAIMS", rel(os.path.join(OB, f)), "must state %r (publish order is not monotone; consumers deduplicate and keep no high-water mark)" % ph)


allsql = rule_migrations()
rule_table(allsql)
rule_index(allsql)
rule_one_head(allsql)
rule_vacuum(allsql)
rule_guards(allsql)
rule_roles()
rule_aclcheck()
rule_ledger()
rule_relay_sql()
rule_relay_flow()
rule_client()
rule_compose()
rule_claims()
rule_obs()
for f in findings:
    print(f)
print("db-outbox-check: %d rules, %d findings" % (len(rules_run), len(findings)))
sys.exit(1 if findings else 0)
