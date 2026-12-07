#!/usr/bin/env python3
"""cqlclass.py - THE one CQL classifier. scripts/cassandra-check.sh imports it; bootstrap/migrate.sh runs it inside the job
(the same file, byte for byte: the check pins its checksum into the runner's image mount). An ALLOWLIST over TOKENS, never a
denylist over text: anything the grammar below does not name is refused (fail closed).

Lanes
  normal       CREATE TABLE app.t (...) [WITH allowlisted options]; CREATE INDEX n ON app.t (col); ALTER TABLE app.t ADD col type
  destructive  TRUNCATE app.t; DROP TABLE app.t; ALTER TABLE app.t DROP col; ALTER TABLE app.t WITH allowlisted options
               (only through migrate.sh --destructive with the operator's --table and --expect-count; every statement must touch that table)
  roles        bootstrap/10-roles.cql / 20-drop-default.cql: keyspaces, ledger tables, roles, grants, DROP ROLE cassandra
Never allowed, any lane: DROP KEYSPACE, ALTER KEYSPACE, USE, DML, BEGIN BATCH, CREATE MATERIALIZED VIEW/TYPE/FUNCTION/TRIGGER/
custom index, quoted identifiers, executable shell-like cqlsh commands, an unterminated statement.
"""
import hashlib, json, os, re, sys

class Refuse(Exception):
    pass

TOK = re.compile(r"""(?P<ws>\s+)|(?P<c>--[^\n]*|//[^\n]*|/\*.*?\*/)|(?P<s>'(?:[^']|'')*'|\$\$.*?\$\$)|(?P<q>"(?:[^"]|"")*")
  |(?P<n>-?\d+(?:\.\d+)?)|(?P<w>[A-Za-z_][A-Za-z0-9_]*)|(?P<p>[(){}\[\],;.:=<>*+/%?@-])""", re.X | re.S)
TYPES = {"text", "ascii", "int", "bigint", "smallint", "tinyint", "uuid", "timeuuid", "timestamp", "date", "boolean",
         "decimal", "double", "float", "varint"}
COMPACTION = {
    "TimeWindowCompactionStrategy": {"compaction_window_unit": {"MINUTES", "HOURS", "DAYS"}, "compaction_window_size": int},
    "SizeTieredCompactionStrategy": {}, "LeveledCompactionStrategy": {}, "UnifiedCompactionStrategy": {},
}
PERMS = {"CREATE", "ALTER", "DROP", "SELECT", "MODIFY", "AUTHORIZE", "DESCRIBE", "EXECUTE"}
IDENT = re.compile(r"^[a-z][a-z0-9_]*$")

def tokenize(text):
    out, pos = [], 0
    while pos < len(text):
        m = TOK.match(text, pos)
        if not m:
            raise Refuse("character %r at offset %d is outside the CQL subset (unterminated string or unknown symbol)" % (text[pos], pos))
        k = m.lastgroup
        if k == "q":
            raise Refuse("quoted identifier at offset %d: refused (lowercase unquoted names only)" % pos)
        if k not in ("ws", "c"):
            t = m.group(k)
            out.append((k, t.lower() if k == "w" else t, m.start(), m.end()))
        pos = m.end()
    return out

def statements(text):
    """-> list of (tokens, source text slice). Every statement must end with ';'."""
    toks, out, cur = tokenize(text), [], []
    for t in toks:
        if t[0] == "p" and t[1] == ";":
            if cur:
                out.append((cur, text[cur[0][2]:cur[-1][3]]))
            cur = []
        else:
            cur.append(t)
    if cur:
        raise Refuse("unterminated statement (no ';') starting with: %s" % " ".join(x[1] for x in cur[:4]))
    return out

class Cur:
    def __init__(self, toks):
        self.t, self.i = toks, 0
    def peek(self, n=0):
        return self.t[self.i + n][1] if self.i + n < len(self.t) else None
    def kind(self):
        return self.t[self.i][0] if self.i < len(self.t) else None
    def eat(self, *words):
        for w in words:
            if self.peek() != w:
                raise Refuse("expected %r, found %r" % (w, self.peek()))
            self.i += 1
    def opt(self, *words):
        n = 0
        while n < len(words) and self.peek(n) == words[n]:
            n += 1
        if n == len(words):
            self.i += n
            return True
        return False
    def ident(self):
        if self.kind() != "w" or not IDENT.match(self.peek()):
            raise Refuse("expected an identifier, found %r" % self.peek())
        v = self.t[self.i][1]; self.i += 1
        return v
    def end(self):
        if self.i != len(self.t):
            raise Refuse("unexpected trailing tokens from %r" % self.peek())
    def num(self):
        if self.kind() != "n" or "." in self.peek():
            raise Refuse("expected an integer, found %r" % self.peek())
        v = int(self.peek()); self.i += 1
        return v
    def string(self):
        if self.kind() != "s":
            raise Refuse("expected a string literal, found %r" % self.peek())
        v = self.peek(); self.i += 1
        return v[1:-1].replace("''", "'") if v[0] == "'" else v[2:-2]

def qname(c, keyspaces):
    ks = c.ident()
    c.eat(".")
    if ks not in keyspaces:
        raise Refuse("keyspace %r is not allowed here (allowed: %s); statements are keyspace-qualified, no USE" % (ks, ", ".join(sorted(keyspaces))))
    return ks, c.ident()

def ctype(c):
    ty = c.ident()
    if ty not in TYPES:
        raise Refuse("column type %r is outside the allowlist %s (no collections, no UDTs, no counters, no frozen)" % (ty, sorted(TYPES)))
    return ty

def options(c, cols=None, ck=None, create=True):
    """WITH ... allowlist. Returns the dict of options set."""
    got = {}
    while True:
        if c.peek() in got or (c.peek() == "clustering" and "clustering_order" in got):
            raise Refuse("table option %r given twice" % c.peek())
        if c.opt("clustering", "order", "by"):
            if not create:
                raise Refuse("CLUSTERING ORDER BY cannot be altered")
            c.eat("(")
            order = []
            while True:
                col = c.ident(); d = c.peek()
                if d not in ("asc", "desc"):
                    raise Refuse("clustering order needs ASC or DESC for %s" % col)
                c.i += 1; order.append((col, d))
                if not c.opt(","):
                    break
            c.eat(")")
            if [o[0] for o in order] != list(ck or [])[:len(order)]:
                raise Refuse("CLUSTERING ORDER BY must list the clustering columns in key order %s" % list(ck or []))
            got["clustering_order"] = order
        elif c.opt("compaction"):
            c.eat("="); c.eat("{")
            m = {}
            while True:
                k = c.string(); c.eat(":")
                m[k] = c.string() if c.kind() == "s" else c.num()
                if not c.opt(","):
                    break
            c.eat("}")
            cls = m.pop("class", None)
            if cls not in COMPACTION:
                raise Refuse("compaction class %r is outside the allowlist %s" % (cls, sorted(COMPACTION)))
            for k, v in m.items():
                spec = COMPACTION[cls].get(k)
                if spec is None or (isinstance(spec, set) and v not in spec) or (spec is int and not isinstance(v, int)):
                    raise Refuse("compaction option %r=%r is outside the allowlist for %s" % (k, v, cls))
            got["compaction"] = (cls, m)
        elif c.peek() in ("default_time_to_live", "gc_grace_seconds"):
            name = c.peek(); c.i += 1; c.eat("=")
            got[name] = c.num()
        elif c.opt("comment"):
            c.eat("="); got["comment"] = c.string()
        else:
            raise Refuse("table option %r is outside the allowlist (clustering order, compaction class, default_time_to_live, gc_grace_seconds, comment); other options change behaviour and go through review" % c.peek())
        if not c.opt("and"):
            break
    return got

def parse_create_table(c, keyspaces):
    ks, t = qname(c, keyspaces)
    c.eat("(")
    cols, pk, ck, inline = {}, [], [], None
    while True:
        if c.opt("primary", "key"):
            if inline is not None or pk:
                raise Refuse("two primary key declarations")
            c.eat("(")
            if c.opt("("):
                while True:
                    pk.append(c.ident())
                    if not c.opt(","):
                        break
                c.eat(")")
            else:
                pk.append(c.ident())
            while c.opt(","):
                ck.append(c.ident())
            c.eat(")")
        else:
            name = c.ident()
            if name in cols:
                raise Refuse("duplicate column %s" % name)
            cols[name] = ctype(c)
            if c.opt("primary", "key"):
                if inline is not None or pk:
                    raise Refuse("two primary key declarations")
                inline = name
            elif c.peek() == "static":
                raise Refuse("static columns are refused")
        if not c.opt(","):
            break
    c.eat(")")
    if inline:
        pk = [inline]
    if not pk:
        raise Refuse("no primary key")
    for k in pk + ck:
        if k not in cols:
            raise Refuse("primary key column %s is not declared" % k)
    if len(set(pk + ck)) != len(pk + ck):
        raise Refuse("repeated primary key column")
    opts = {}
    if c.opt("with"):
        opts = options(c, cols, ck)
    c.end()
    return {"kind": "create_table", "target": "%s.%s" % (ks, t), "table": t, "cols": cols, "pk": pk, "ck": ck, "opts": opts}

def parse_normal(toks):
    c = Cur(toks)
    if c.opt("create", "table"):
        c.opt("if", "not", "exists")
        return parse_create_table(c, {"app"})
    if c.opt("create", "index"):
        c.opt("if", "not", "exists")
        name = c.ident(); c.eat("on")
        ks, t = qname(c, {"app"})
        c.eat("(")
        if c.peek() in ("keys", "values", "entries", "full"):
            raise Refuse("collection index forms are refused")
        col = c.ident(); c.eat(")"); c.end()
        return {"kind": "create_index", "target": "%s.%s" % (ks, t), "table": t, "name": name, "col": col}
    if c.opt("alter", "table"):
        ks, t = qname(c, {"app"})
        if not c.opt("add"):
            raise Refuse("ALTER TABLE %s.%s: only ADD <column> <type> is allowed in the normal lane (DROP, RENAME, WITH go through the destructive lane)" % (ks, t))
        col = c.ident(); ty = ctype(c); c.end()
        return {"kind": "alter_add", "target": "%s.%s" % (ks, t), "table": t, "col": col, "type": ty}
    head = " ".join(x[1] for x in toks[:3])
    hint = " (destructive lane: migrate.sh --destructive --table --expect-count)" if toks and toks[0][1] in ("drop", "truncate", "alter") else ""
    raise Refuse("statement kind not allowed: %s%s" % (head, hint))

def parse_destructive(toks):
    c = Cur(toks)
    if c.opt("truncate"):
        c.opt("table"); ks, t = qname(c, {"app"}); c.end()
        return {"kind": "truncate", "target": "%s.%s" % (ks, t)}
    if c.opt("drop", "table"):
        c.opt("if", "exists"); ks, t = qname(c, {"app"}); c.end()
        return {"kind": "drop_table", "target": "%s.%s" % (ks, t)}
    if c.opt("alter", "table"):
        ks, t = qname(c, {"app"})
        if c.opt("drop"):
            col = c.ident(); c.end()
            return {"kind": "alter_drop", "target": "%s.%s" % (ks, t), "col": col}
        if c.opt("with"):
            o = options(c, create=False); c.end()
            return {"kind": "alter_with", "target": "%s.%s" % (ks, t), "opts": o}
        raise Refuse("destructive ALTER TABLE: only DROP <column> or WITH <allowlisted options>")
    raise Refuse("statement kind not allowed even in the destructive lane: %s" % " ".join(x[1] for x in toks[:3]))

ROLE_KS = {"app", "app_ledger", "system_views"}

def pwref(c):
    v = c.string()
    if not re.match(r"^@PW:[a-z_]+@$", v):
        raise Refuse("a role password must be the placeholder '@PW:<name>@' (never a literal)")
    return v[4:-1]

def boolean(c):
    v = c.peek()
    if v not in ("true", "false"):
        raise Refuse("expected true or false, found %r" % v)
    c.i += 1
    return v == "true"

def replication(c):
    c.eat("with", "replication", "=", "{")
    if c.string() != "class":
        raise Refuse("replication map must start with 'class'")
    c.eat(":")
    if c.string() != "NetworkTopologyStrategy":
        raise Refuse("keyspaces use NetworkTopologyStrategy (SimpleStrategy is disabled by guardrail)")
    dcs = {}
    while c.opt(","):
        dc = c.string(); c.eat(":"); dcs[dc] = c.num()
    c.eat("}")
    return dcs

def parse_roles(toks):
    c = Cur(toks)
    if c.opt("alter", "keyspace"):
        ks = c.ident()
        if ks not in ("system_auth", "system_traces", "system_distributed"):
            raise Refuse("ALTER KEYSPACE %s is refused (only the three system keyspaces whose default SimpleStrategy replication is wrong)" % ks)
        dcs = replication(c); c.end()
        return {"kind": "alter_keyspace", "ks": ks, "dcs": dcs}
    if c.opt("create", "keyspace"):
        c.opt("if", "not", "exists"); ks = c.ident()
        if ks not in ("app", "app_ledger"):
            raise Refuse("keyspace %s is not one of the module's keyspaces" % ks)
        dcs = replication(c)
        if c.opt("and", "durable_writes", "="):
            if not boolean(c):
                raise Refuse("durable_writes = false is refused")
        c.end()
        return {"kind": "create_keyspace", "ks": ks, "dcs": dcs}
    if c.opt("create", "table"):
        c.opt("if", "not", "exists")
        return parse_create_table(c, {"app_ledger"})
    if c.opt("create", "role"):
        c.opt("if", "not", "exists"); r = c.ident()
        c.eat("with", "password", "="); pw = pwref(c)
        login = sup = None; dcs = None
        while c.opt("and"):
            if c.opt("login", "="):
                login = boolean(c)
            elif c.opt("superuser", "="):
                sup = boolean(c)
            elif c.opt("access", "to", "datacenters", "{"):
                dcs = []
                while True:
                    dcs.append(c.string())
                    if not c.opt(","):
                        break
                c.eat("}")
            else:
                raise Refuse("CREATE ROLE option %r is outside the allowlist" % c.peek())
        c.end()
        if login is None or sup is None:
            raise Refuse("CREATE ROLE must state LOGIN and SUPERUSER explicitly")
        return {"kind": "create_role", "role": r, "pw": pw, "login": login, "superuser": sup, "dcs": dcs}
    if c.opt("alter", "role"):
        r = c.ident(); c.eat("with", "password", "="); pw = pwref(c); c.end()
        return {"kind": "alter_role", "role": r, "pw": pw}
    if c.opt("grant"):
        perm = c.ident().upper()
        if perm not in PERMS:
            raise Refuse("permission %s is outside %s (no ALL PERMISSIONS)" % (perm, sorted(PERMS)))
        c.eat("on")
        if c.opt("keyspace"):
            ks = c.ident()
            if ks not in ROLE_KS:
                raise Refuse("grant on keyspace %s is not allowed" % ks)
            res = "<keyspace %s>" % ks
        elif c.opt("table"):
            ks, t = qname(c, ROLE_KS)
            res = "<table %s.%s>" % (ks, t)
        else:
            raise Refuse("GRANT target must be KEYSPACE or TABLE (no ALL KEYSPACES, no roles, no functions)")
        c.eat("to"); r = c.ident(); c.end()
        return {"kind": "grant", "role": r, "perm": perm, "res": res}
    if c.opt("drop", "role", "if", "exists", "cassandra"):
        c.end()
        return {"kind": "drop_default_role"}
    raise Refuse("statement kind not allowed in the roles lane: %s" % " ".join(x[1] for x in toks[:3]))

PARSERS = {"normal": parse_normal, "destructive": parse_destructive, "roles": parse_roles}

def classify_text(text, lane):
    out = []
    for toks, src in statements(text):
        try:
            d = PARSERS[lane](toks)
        except Refuse as e:
            raise Refuse("statement %d (%s ...): %s" % (len(out) + 1, " ".join(x[1] for x in toks[:4]), e))
        d["src"] = src
        out.append(d)
    return out

MIG = re.compile(r"^(\d{4})_[a-z0-9_]+\.cql$")

def migration_files(d):
    names = sorted(f for f in os.listdir(d) if os.path.isfile(os.path.join(d, f)) and f != "README.md")
    for f in names:
        if not MIG.match(f):
            raise Refuse("%s: migration files are named NNNN_name.cql" % f)
    for i, f in enumerate(names, 1):
        if int(f[:4]) != i:
            raise Refuse("%s: versions must run 0001, 0002, ... without gaps or repeats (forward-only)" % f)
    return names

def build_model(d):
    """Apply every migration in order; returns {table: {cols, pk, ck, opts, indexes}}. Raises Refuse with file:statement."""
    tables = {}
    for f in migration_files(d):
        try:
            stmts = classify_text(open(os.path.join(d, f), encoding="utf-8").read(), "normal")
        except Refuse as e:
            raise Refuse("%s: %s" % (f, e))
        if not stmts:
            raise Refuse("%s: no statements" % f)
        for s in stmts:
            t = s.get("table")
            if s["kind"] == "create_table":
                if t in tables:
                    raise Refuse("%s: table %s created twice" % (f, t))
                tables[t] = {"cols": dict(s["cols"]), "pk": s["pk"], "ck": s["ck"], "opts": s["opts"], "indexes": []}
            elif t not in tables:
                raise Refuse("%s: %s names a table no earlier migration created" % (f, s["kind"]))
            elif s["kind"] == "alter_add":
                if s["col"] in tables[t]["cols"]:
                    raise Refuse("%s: column %s.%s already exists" % (f, t, s["col"]))
                tables[t]["cols"][s["col"]] = s["type"]
            elif s["kind"] == "create_index":
                if s["col"] not in tables[t]["cols"]:
                    raise Refuse("%s: index column %s.%s does not exist" % (f, t, s["col"]))
                tables[t]["indexes"].append({"name": s["name"], "col": s["col"]})
    return tables

def sha(path):
    return hashlib.sha256(open(path, "rb").read()).hexdigest()

def render(text, secdir):
    def lit(m):
        p = os.path.join(secdir, "cassandra_%s_password" % m.group(1))
        if not os.path.isfile(p):                      # application roles added by a user of the unit live in <secrets>/roles
            p = os.path.join(secdir, "roles", "cassandra_%s_password" % m.group(1))
        pw = open(p, encoding="utf-8").read()
        if pw.endswith("\n"):
            pw = pw[:-1]
        return "'" + pw.replace("'", "''") + "'"
    out = re.sub(r"'@PW:([a-z_]+)@'", lit, text)
    if "@PW:" in out:
        raise Refuse("unresolved password placeholder")
    return out

def main(a):
    cmd = a[0]
    try:
        if cmd == "classify":                  # classify FILE... : normal lane, one file each, with directory sequence rules
            d = os.path.dirname(a[1]) or "."
            migration_files(d)
            for f in a[1:]:
                n = len(classify_text(open(f, encoding="utf-8").read(), "normal"))
                if n == 0:
                    raise Refuse("%s: no statements" % f)
                print("ok %s %d statements" % (os.path.basename(f), n))
        elif cmd == "model":
            print(json.dumps(build_model(a[1]), sort_keys=True))
        elif cmd == "split":                   # split LANE FILE OUTDIR [GUARD_TABLE]
            lane, f, out = a[1], a[2], a[3]
            ss = classify_text(open(f, encoding="utf-8").read(), lane)
            if not ss:
                raise Refuse("no statements")
            if lane == "destructive":
                if len(a) < 5 or not re.match(r"^app\.[a-z][a-z0-9_]*$", a[4]):
                    raise Refuse("the destructive lane needs --table app.<name>")
                for s in ss:
                    if s["target"] != a[4]:
                        raise Refuse("statement touches %s but the operator named %s" % (s["target"], a[4]))
            os.makedirs(out, exist_ok=True)
            for i, s in enumerate(ss, 1):
                open(os.path.join(out, "%03d.cql" % i), "w").write(s["src"] + ";\n")
                if s["kind"] == "create_table" and lane == "normal":
                    open(os.path.join(out, "%03d.post" % i), "w").write("".join("REVOKE %s ON TABLE %s FROM app_migrator;\n" % (p_, s["target"]) for p_ in ("DROP", "MODIFY", "SELECT", "SELECT_MASKED", "UNMASK", "AUTHORIZE")))   # ALTER stays: the one per-table grant (never keyspace-wide); AUTHORIZE goes last

            print(len(ss))
        elif cmd == "render":
            sys.stdout.write(render(open(a[1], encoding="utf-8").read(), a[2]))
        elif cmd == "sha":
            print(sha(a[1]))
        else:
            raise Refuse("unknown command %s" % cmd)
    except Refuse as e:
        print("REFUSED: %s" % e, file=sys.stderr)
        return 1
    return 0

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
