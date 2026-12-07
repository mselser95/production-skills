#!/usr/bin/env python3
"""migration_policy.py - the ONE classifier for SQL files of this unit. The hermetic check imports it; an operator runs
`python3 -I migration_policy.py --receipt DIR` and passes the printed sha256 to the runner (MIGRATE_POLICY_RECEIPT), which recomputes it
from the bytes it sees. Standard library only. Findings are (RULE, message) pairs.

Migration files: an ALLOWLIST of statement kinds (CREATE TABLE app.x, ALTER TABLE app.x ADD one item, CREATE INDEX, CREATE VIEW app.x),
`SET XACT_ABORT ON;` first, GO between batches, nothing else. Everything the allowlist does not name is refused."""
import hashlib, os, re, sys

TOK = re.compile(r"""(?P<ws>\s+)|(?P<c>--[^\n]*|/\*.*?\*/)|(?P<s>[Nn]?'(?:[^']|'')*')|(?P<q>\[(?:[^\]]|\]\])*\]|"(?:[^"]|"")*")|(?P<v>\$\([A-Za-z_][A-Za-z0-9_]*\))|(?P<w>@@?[A-Za-z0-9_]+|0[xX][0-9A-Fa-f]*|[A-Za-z_#][A-Za-z0-9_$#]*|\d+(?:\.\d+)?)|(?P<p>.)""", re.S)
FILE = re.compile(r"^(\d{4})_([a-z][a-z0-9_]*)\.sql$")
TYPES = {"bigint", "int", "smallint", "tinyint", "bit", "decimal", "numeric", "uniqueidentifier", "datetime2", "date", "time", "datetimeoffset",
         "nvarchar", "varchar", "nchar", "char", "varbinary", "binary", "rowversion", "sysname"}
IMPRECISE = {"float", "real", "money", "smallmoney"}
MONEY_NAME = re.compile(r"(amount|price|cost|total|balance|fee|tax|rate)", re.I)
FORBIDDEN = {"EXEC", "EXECUTE", "INTO", "OPENROWSET", "OPENQUERY", "OPENDATASOURCE", "XP_CMDSHELL", "SP_EXECUTESQL", "BEGIN", "COMMIT", "ROLLBACK", "TRAN",
             "TRANSACTION", "USE", "GRANT", "DENY", "REVOKE", "DROP", "TRUNCATE", "DELETE", "UPDATE", "INSERT", "MERGE", "SHUTDOWN", "WAITFOR", "BACKUP",
             "RESTORE", "CHECKPOINT", "DBCC", "KILL", "RECONFIGURE", "IDENTITY_INSERT", "TRIGGER", "PROCEDURE", "FUNCTION", "ASSEMBLY", "LOGIN", "USER", "ROLE"}


def tokenize(text):
    """-> list of (kind, text, line); kinds: w word, i quoted identifier, s string, v sqlcmd variable, p punctuation. Comments dropped."""
    out, line = [], 1
    for m in TOK.finditer(text):
        k, t = m.lastgroup, m.group()
        if k == "q":
            k, t = "i", (t[1:-1].replace("]]", "]") if t[0] == "[" else t[1:-1].replace('""', '"'))
        if k not in ("ws", "c"):
            out.append((k, t, line))
        line += t.count("\n") if k in ("ws", "c", "s") else 0
    return out


def statements(text):
    """-> list of token lists; a batch separator is the one-element list [('go','GO',n)]; a statement ends at `;` or at GO on a line of its own."""
    toks = tokenize(text)
    per_line = {}
    for k, t, ln in toks:
        per_line[ln] = per_line.get(ln, 0) + 1
    out, cur = [], []
    for tok in toks:
        k, t, ln = tok
        if k == "w" and t.upper() == "GO" and per_line[ln] == 1:
            if cur: out.append(cur)
            cur = []; out.append([("go", "GO", ln)]); continue
        if k == "p" and t == ";":
            if cur: out.append(cur)
            cur = []; continue
        cur.append(tok)
    if cur: out.append(cur)
    return out


def U(tok): return tok[1].upper() if tok[0] == "w" else None
def name(tok): return tok[1].lower() if tok[0] in ("w", "i") else None


def canon(toks):
    s = " ".join(t[1] for t in toks)
    s = re.sub(r" ?\. ?", ".", s); s = re.sub(r" ,", ",", s); s = re.sub(r" ?: : ?", "::", s); s = re.sub(r"\( ", "(", s); s = re.sub(r" \)", ")", s)
    return s


def split_commas(toks):
    items, cur, d = [], [], 0
    for t in toks:
        if t[1] == "(" and t[0] == "p": d += 1
        if t[1] == ")" and t[0] == "p": d -= 1
        if t[1] == "," and t[0] == "p" and d == 0: items.append(cur); cur = []
        else: cur.append(t)
    items.append(cur)
    return items


def match_paren(toks, i):
    d = 0
    for j in range(i, len(toks)):
        if toks[j][0] == "p" and toks[j][1] == "(": d += 1
        elif toks[j][0] == "p" and toks[j][1] == ")":
            d -= 1
            if d == 0: return j
    return -1


def star_findings(toks):
    """a select-star: `*` right after SELECT / DISTINCT / ALL / `,` / `.`; COUNT(*) and arithmetic are not."""
    n = 0
    for i, t in enumerate(toks):
        if t[0] == "p" and t[1] == "*" and i > 0:
            pv = toks[i - 1]
            if (pv[0] == "w" and pv[1].upper() in ("SELECT", "DISTINCT", "ALL")) or (pv[0] == "p" and pv[1] in (",", ".")) or \
               (pv[0] == "p" and pv[1] == ")" and i > 2 and toks[i - 2][0] == "w" and toks[i - 2][1].isdigit()):
                n += 1
    return n


def nolock_findings(toks):
    n = 0
    for i, t in enumerate(toks):
        if t[0] == "w" and t[1].upper() in ("NOLOCK", "READUNCOMMITTED"): n += 1
        if t[0] == "w" and t[1].upper() == "READ" and i + 1 < len(toks) and toks[i + 1][0] == "w" and toks[i + 1][1].upper() == "UNCOMMITTED": n += 1
    return n


def qname(toks, i):
    """schema.name at i -> (schema, name, next index) or None"""
    if i + 2 < len(toks) and name(toks[i]) and toks[i + 1][1] == "." and name(toks[i + 2]):
        return name(toks[i]), name(toks[i + 2]), i + 3
    return None


def column_or_constraint(item, where, schema_ok, out):
    """one item of a CREATE TABLE body / the one item of ALTER TABLE ADD. Returns 'pk' when it is the primary key constraint."""
    if not item: out.append(("SCHEMA", "%s: empty item" % where)); return None
    if U(item[0]) == "CONSTRAINT":
        w = [U(t) for t in item]
        if len(item) < 3: out.append(("SCHEMA", "%s: bad constraint" % where)); return None
        if w[2:4] == ["PRIMARY", "KEY"]:
            if len(w) < 5 or w[4] not in ("CLUSTERED", "NONCLUSTERED"):
                out.append(("SCHEMA", "%s: PRIMARY KEY must say CLUSTERED or NONCLUSTERED (the clustering decision is stated)" % where))
            return "pk"
        if w[2] == "UNIQUE" or w[2:4] == ["FOREIGN", "KEY"] or w[2] in ("CHECK", "DEFAULT"): return None
        out.append(("SCHEMA", "%s: constraint kind %r is not on the allowlist" % (where, item[2][1]))); return None
    cname = name(item[0]); ty = name(item[1]) if len(item) > 1 else None
    if not cname or not ty: out.append(("SCHEMA", "%s: unreadable column definition" % where)); return None
    if ty in IMPRECISE: out.append(("SCHEMA", "%s: column %s uses imprecise type %s (use decimal)" % (where, cname, ty)))
    elif ty not in TYPES: out.append(("SCHEMA", "%s: column %s type %s is not on the allowlist (datetime2 not datetime, no text/image/timestamp)" % (where, cname, ty)))
    elif MONEY_NAME.search(cname) and ty not in ("decimal", "numeric", "int", "bigint", "smallint", "tinyint") and not re.search(r"(rate|tax)", cname):
        out.append(("SCHEMA", "%s: money-like column %s must be decimal" % (where, cname)))
    ws = [U(t) for t in item[2:]]
    if "PRIMARY" in ws or "REFERENCES" in ws or "UNIQUE" in ws: out.append(("SCHEMA", "%s: column %s carries an inline key; name it as a table-level CONSTRAINT" % (where, cname)))
    return None


def check_create_table(st, i, where, schema_ok, out):
    q = qname(st, i + 2)
    if not q or q[0] not in schema_ok: out.append(("SCHEMA", "%s: CREATE TABLE needs a name in schema %s" % (where, "/".join(sorted(schema_ok))))); return None
    j = q[2]
    if j >= len(st) or st[j][1] != "(": out.append(("SCHEMA", "%s: CREATE TABLE without a column list (CTAS-like forms are refused)" % where)); return None
    e = match_paren(st, j)
    if e < 0 or e != len(st) - 1: out.append(("SCHEMA", "%s: CREATE TABLE must end at its closing parenthesis" % where)); return None
    pks = 0
    for it in split_commas(st[j + 1:e]):
        if column_or_constraint(it, where, schema_ok, out) == "pk": pks += 1
    if pks != 1: out.append(("SCHEMA", "%s: table %s.%s has %d primary key constraints (a heap is refused: exactly one named PRIMARY KEY CLUSTERED|NONCLUSTERED)" % (where, q[0], q[1], pks)))
    return q[1]


IDX = re.compile(r"^CREATE (UNIQUE )?((CLUSTERED|NONCLUSTERED) )?INDEX \w+ ON app\.\w+ ?\(\w+( (ASC|DESC))?(, \w+( (ASC|DESC))?)*\)( INCLUDE ?\(\w+(, \w+)*\))?$", re.I)


def classify_migration(text, where):
    out = []
    sts = statements(text)
    real = [s for s in sts if s[0][0] != "go"]
    if not real or canon(real[0]).upper() != "SET XACT_ABORT ON":
        out.append(("XACT-ABORT", "%s: the first statement must be SET XACT_ABORT ON;" % where))
    for k in range(len(sts)):
        st = sts[k]
        if st[0][0] == "go": continue
        c = canon(st); w = [U(t) for t in st]
        for t in st:
            if t[0] == "w" and t[1].upper() in FORBIDDEN:
                out.append(("MIGRATION", "%s: %s is not allowed in a migration file (the runner owns transactions; privileges and destructive changes are not migrations)" % (where, t[1].upper()))); break
        if nolock_findings(st): out.append(("NOLOCK", "%s: a NOLOCK/READUNCOMMITTED hint is refused (READ_COMMITTED_SNAPSHOT is the answer)" % where))
        if c.upper() == "SET XACT_ABORT ON": continue
        if w[:2] == ["CREATE", "TABLE"]: check_create_table(st, 0, where, {"app"}, out)
        elif w[:2] == ["ALTER", "TABLE"]:
            q = qname(st, 2)
            if not q or q[0] != "app" or q[2] >= len(st) or U(st[q[2]]) != "ADD": out.append(("MIGRATION", "%s: only ALTER TABLE app.<t> ADD <one column or constraint> is allowed" % where)); continue
            body = st[q[2] + 1:]
            if len(split_commas(body)) != 1 or any(U(t) in ("COLUMN",) for t in body[:1]): out.append(("MIGRATION", "%s: ALTER TABLE ADD takes exactly one item" % where)); continue
            column_or_constraint(body, where, {"app"}, out)
        elif w[:1] == ["CREATE"] and "INDEX" in w[:4]:
            if not IDX.match(c): out.append(("MIGRATION", "%s: CREATE INDEX shape is outside the allowlist: %s" % (where, c[:80])))
        elif w[:2] == ["CREATE", "VIEW"]:
            q = qname(st, 2)
            if not q or q[0] != "app": out.append(("MIGRATION", "%s: CREATE VIEW needs a name in schema app" % where)); continue
            rest = [U(t) for t in st[q[2]:]]
            if rest[:3] == ["WITH", "SCHEMABINDING", "AS"]: rest = rest[3:]
            elif rest[:1] == ["AS"]: rest = rest[1:]
            else: out.append(("MIGRATION", "%s: CREATE VIEW app.x [WITH SCHEMABINDING] AS SELECT ..." % where)); continue
            if rest[:1] != ["SELECT"] or "FROM" not in rest: out.append(("MIGRATION", "%s: a view body is one SELECT ... FROM ..." % where))
            if star_findings(st): out.append(("VIEW-STAR", "%s: SELECT * in a view (list the columns)" % where))
        else: out.append(("MIGRATION", "%s: statement kind is not on the allowlist: %s" % (where, " ".join(t[1] for t in st[:3]))))
    return out


def classify_ledger(text, where):
    """bootstrap/ledger.sql: exactly the three guarded statements; the table obeys the schema rules."""
    out = []
    for st in statements(text):
        c = canon(st); w = [U(t) for t in st]
        if re.match(r"^IF SCHEMA_ID ?\(N'(app|migrations)'\) IS NULL EXEC ?\(N'CREATE SCHEMA (app|migrations) AUTHORIZATION dbo'\)$", c, re.I): continue
        if re.match(r"IF OBJECT_ID ?\(N'migrations\.ledger', N'U'\) IS NULL CREATE TABLE ", c, re.I):
            k = [n for n, t in enumerate(st) if U(t) == "CREATE"][0]
            check_create_table(st, k, where, {"migrations"}, out)
            continue
        out.append(("SCHEMA", "%s: statement outside the ledger file's allowlist: %s" % (where, c[:60])))
    return out


def sql_files(unit_dir, sub):
    d = os.path.join(unit_dir, sub)
    return [os.path.join(d, f) for f in sorted(os.listdir(d)) if f.endswith(".sql")] if os.path.isdir(d) else []


def classify_dir(mig_dir):
    out, files = [], []
    for f in sorted(os.listdir(mig_dir)):
        if f == "README.md": continue
        m = FILE.match(f)
        if not m: out.append(("MIGRATION", "%s: not NNNN_snake_case.sql (the runner refuses any other file)" % f)); continue
        files.append((int(m.group(1)), f))
    for n, (v, f) in enumerate(files, 1):
        if v != n: out.append(("MIGRATION", "%s: versions must be contiguous from 0001 (expected %04d)" % (f, n))); break
    for v, f in files:
        out += classify_migration(open(os.path.join(mig_dir, f), encoding="utf-8").read(), f)
    return out, [f for _, f in files]


def receipt(mig_dir, names):
    lines = "".join("%s  %s\n" % (hashlib.sha256(open(os.path.join(mig_dir, f), "rb").read()).hexdigest(), f) for f in names)
    return hashlib.sha256(lines.encode()).hexdigest()


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--receipt":
        fs, names = classify_dir(sys.argv[2])
        if fs:
            for r, m in fs: print("FAIL %s: %s" % (r, m), file=sys.stderr)
            sys.exit(1)
        print(receipt(sys.argv[2], names)); sys.exit(0)
    print("usage: migration_policy.py --receipt MIGRATIONS_DIR", file=sys.stderr); sys.exit(2)
