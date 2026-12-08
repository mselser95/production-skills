#!/usr/bin/env python3
"""explain-check.py [--module-dir SQLITE_DIR]: query-plan gate, hermetic (SQLite is in the standard library).

Migrates a throwaway database, seeds EVERY table by introspection (a generator, see seed()), runs ANALYZE, then
EXPLAIN QUERY PLAN for every queries/NAME.sql against NAME.expect, whose lines are:
  table: T[, T2]        the hot table(s); each must appear in the query's FROM/JOIN list (aliases are resolved)
  uses: INDEX[, INDEX]  MANDATORY: indexes that exist after migration and that the plan must use
  scan-ok: T - reason   a table the query may scan (a table in the plan is either in `table:` or here, with a reason)
  no-temp-btree: yes    fail on USE TEMP B-TREE FOR ORDER BY
  allow-index-scan: yes permit an ordered index walk that ends at LIMIT (`SCAN T USING INDEX ...`)
  allow-scan: yes       waive every scan check
Fails (exit 1, one `FAIL EXPLAIN:` line each) on a query with no expectation, a table the query does not use, a missing
`uses`, an unknown index, any SCAN of a hot table or of an alias of one, a forbidden temp b-tree, or a plan that does not
use the named index. A table the generator could not seed fails every query that reads it unless gates/seed/<table>.sql supplies rows.
Plans on synthetic data can differ from production, see README.md.
`uses:` is checked against the index names the plan really names (USING [COVERING] INDEX x), and a SEARCH over an AUTOMATIC index counts
as a scan of that table. Exit 0 clean (last line `explain-check: N queries ok`), 1 findings, 2 usage or self-error."""
import glob, itertools, os, re, subprocess, sys, tempfile, sqlite3
sys.dont_write_bytecode = True

here = os.path.dirname(os.path.abspath(__file__))
M = os.path.abspath(os.path.join(here, ".."))
if len(sys.argv) == 3 and sys.argv[1] == "--module-dir": M = os.path.abspath(sys.argv[2])
elif len(sys.argv) != 1:
    print("usage: explain-check.py [--module-dir SQLITE_DIR]", file=sys.stderr); sys.exit(2)
sys.path.insert(0, os.path.join(M, "bootstrap"))
import migrate  # the one tokenizer
fails = []
def fail(m): fails.append("FAIL EXPLAIN: " + m)
ROWS = 300

def seed(c, M):
    """Fill every table (parents before children) with ROWS rows. A hand-written gates/seed/<table>.sql replaces the generator
    for that table. Otherwise: per column a pool of candidate values (generated columns are skipped, nullable self-references
    stay NULL, composite foreign keys take a whole real parent row), and the combination with the smallest total index that the
    table's CHECK / NOT NULL / key constraints accept is used for all rows (INSERT OR IGNORE absorbs unique-index collisions).
    Returns the tables that stayed empty."""
    tabs = [r[0] for r in c.execute("SELECT name FROM sqlite_schema WHERE type='table' AND name NOT LIKE 'sqlite_%' AND name <> 'schema_migrations'")]
    deps = {t: {r[2] for r in c.execute('PRAGMA foreign_key_list("%s")' % t)} - {t} for t in tabs}
    order, left = [], set(tabs)
    while left:
        ready = sorted(t for t in left if deps[t] <= set(order))
        if not ready: ready = sorted(left)
        order += ready; left -= set(ready)
    unseeded = []; parents = {}
    INT = lambda: [lambda i: 1700000000 + i * 3600, lambda i: i + 1, lambda i: i % 3, lambda i: 1, lambda i: 0, lambda i: -1, lambda i: i % 10 + 1]
    TXT = lambda: [lambda i: "v-%d" % i, lambda i: "USD", lambda i: "receive", lambda i: "x", lambda i: "a", lambda i: "b", lambda i: "active"]
    for t in order:
        sf = os.path.join(M, "gates", "seed", t + ".sql")
        if os.path.exists(sf):
            try:
                for st in migrate.split_statements(open(sf, encoding="utf-8").read()): c.execute(st)
            except sqlite3.Error as e: fail("seed file gates/seed/%s.sql does not run: %s" % (t, e))
            if c.execute('SELECT count(*) FROM "%s"' % t).fetchone()[0] == 0: unseeded.append(t)
            continue
        info = [r for r in c.execute('PRAGMA table_xinfo("%s")' % t) if r[6] == 0]
        groups = {}
        for (fid, seq, ptab, frm, to, *_r) in c.execute('PRAGMA foreign_key_list("%s")' % t): groups.setdefault(fid, []).append((seq, frm, ptab, to))
        fkcol = {}
        for fid, parts in groups.items():
            parts.sort()
            for pos, (_s, frm, ptab, _to) in enumerate(parts): fkcol[frm] = (fid, pos, ptab, tuple(x[3] for x in parts))
        pools = []
        for _, name, typ, nn, dflt, pk, _h in info:
            ty = (typ or "").upper()
            if name in fkcol and fkcol[name][2] == t:
                pools.append([("null", None)] if not nn else [("n", f) for f in (INT() if "INT" in ty else TXT())])
            elif name in fkcol: pools.append([("fk", fkcol[name])] + ([("null", None)] if not nn else []))
            elif "INT" in ty: pools.append([("n", f) for f in INT()])
            elif ty in ("REAL", "FLOAT", "DOUBLE"): pools.append([("n", lambda i: float(i) + 1.0)])
            elif ty == "BLOB": pools.append([("n", lambda i: b"b%d" % i)])
            else: pools.append([("n", f) for f in TXT()])
        cols = ",".join('"%s"' % r[1] for r in info); ph = ",".join("?" * len(info))
        def vals(combo, i):
            out = []
            for (kind, f) in combo:
                if kind == "fk":
                    fid, pos, ptab, tocols = f
                    key = (ptab, tocols)
                    if key not in parents:
                        sel = ",".join('"%s"' % x if x else "rowid" for x in tocols)
                        parents[key] = c.execute('SELECT %s FROM "%s" LIMIT 5000' % (sel, ptab)).fetchall()
                    out.append(parents[key][i % len(parents[key])][pos] if parents[key] else None)
                elif kind == "null": out.append(None)
                else: out.append(f(i))
            return out
        combos = sorted(itertools.islice(itertools.product(*[list(enumerate(p)) for p in pools]), 40000), key=lambda cb: sum(ix for ix, _ in cb))
        for cb in combos[:4096]:
            combo = [x for _, x in cb]
            try:
                c.execute("SAVEPOINT s"); c.execute('INSERT INTO "%s" (%s) VALUES (%s)' % (t, cols, ph), vals(combo, 0)); c.execute("ROLLBACK TO s"); c.execute("RELEASE s")
            except sqlite3.Error:
                c.execute("ROLLBACK TO s"); c.execute("RELEASE s"); continue
            c.executemany('INSERT OR IGNORE INTO "%s" (%s) VALUES (%s)' % (t, cols, ph), [vals(combo, i) for i in range(ROWS)])
            break
        if c.execute('SELECT count(*) FROM "%s"' % t).fetchone()[0] == 0: unseeded.append(t)
    return unseeded

def from_tables(sql):
    """{alias_or_name: table} from the FROM/JOIN list of a query (tokenised, so quoting and AS are handled)."""
    tk = [t for t in migrate.tokens(sql)]; res = {}
    for k, (kind, w) in enumerate(tk):
        if kind == "w" and w.upper() in ("FROM", "JOIN") or (kind == "p" and w == "," and False):
            j = k + 1
            while j < len(tk):
                if tk[j][0] not in ("w", "i"): break
                tab = tk[j][1]; j += 1
                if j + 1 < len(tk) and tk[j][1] == "." and tk[j + 1][0] in ("w", "i"): tab = tk[j + 1][1]; j += 2
                alias = tab
                if j < len(tk) and tk[j][0] == "w" and tk[j][1].upper() == "AS": j += 1
                if j < len(tk) and tk[j][0] in ("w", "i") and tk[j][1].upper() not in ("WHERE", "JOIN", "LEFT", "INNER", "CROSS", "ON", "ORDER", "GROUP", "LIMIT", "USING", "NATURAL", "RIGHT", "OUTER", "HAVING", "UNION", "WINDOW", "INDEXED", "NOT"):
                    alias = tk[j][1]; j += 1
                res[alias.lower()] = tab.lower(); res.setdefault(tab.lower(), tab.lower())
                if j < len(tk) and tk[j][1] == ",": j += 1; continue
                break
    return res

def _gate():
    with tempfile.TemporaryDirectory() as td:
        db = os.path.join(td, "t.db")
        r = subprocess.run([sys.executable, "-I", "-B", os.path.join(M, "bootstrap", "migrate.py"), db, "--dir", os.path.join(M, "migrations"),
                            "--pragmas", os.path.join(M, "pragmas.sql")], capture_output=True, text=True)
        if r.returncode != 0:
            fail("migrations do not apply: " + (r.stderr or r.stdout).strip()[:200]); print("\n".join(fails)); sys.exit(1)
        c = sqlite3.connect(db, isolation_level=None); c.execute("PRAGMA foreign_keys = ON")
        c.execute("BEGIN"); unseeded = seed(c, M); c.execute("COMMIT"); c.execute("ANALYZE")
        if unseeded: print("NOTE unseeded: %s (planned EMPTY; a query that reads one fails below)" % ", ".join(unseeded))
        indexes = {r[0] for r in c.execute("SELECT name FROM sqlite_schema WHERE type='index'")}
        qs = sorted(glob.glob(os.path.join(M, "queries", "*.sql")))
        if not qs: fail("no queries/*.sql: a hot path without a plan check")
        for q in qs:
            name = os.path.basename(q)[:-4]; ep = q[:-4] + ".expect"
            if not os.path.exists(ep): fail("%s has no %s.expect" % (name, name)); continue
            exp, scanok = {}, {}
            for l in open(ep, encoding="utf-8"):
                if ":" in l and not l.lstrip().startswith("#"):
                    k, v = l.split(":", 1); k, v = k.strip(), v.strip()
                    if k == "scan-ok":
                        parts = re.split(r"\s+[\u2014-]+\s+", v, maxsplit=1); nm = parts[0]; why = parts[1] if len(parts) > 1 else ""
                        nm = nm.strip().lower()
                        if not why.strip(): fail("%s.expect: `scan-ok: %s` needs a reason after a dash" % (name, nm))
                        scanok[nm] = why.strip()
                    else: exp[k] = v
            sql = open(q, encoding="utf-8").read()
            hot = [x.strip().lower() for x in exp.get("table", "").split(",") if x.strip()]
            if not hot: fail("%s.expect names no table" % name)
            ft = from_tables(sql); real = set(ft.values())
            for h in hot:
                if h not in real: fail("%s.expect names table %s which the query does not read (FROM: %s)" % (name, h, ", ".join(sorted(real)) or "none"))
            for t_ in sorted(real):
                if t_ not in hot and t_ not in scanok:
                    fail("%s reads table %s which the expectation neither lists (with its index) nor allows (`scan-ok: %s - reason`)" % (name, t_, t_))
                if t_ in unseeded: fail("%s reads table %s which the generator could not seed: add gates/seed/%s.sql" % (name, t_, t_))
            uses = [x.strip() for x in exp.get("uses", "").split(",") if x.strip()]
            if not uses: fail("%s.expect has no `uses:` index (mandatory)" % name)
            for u in uses:
                if u not in indexes: fail("%s.expect names index %s which does not exist after migration" % (name, u))
            try:
                args = {n: 1 for n in re.findall(r":([A-Za-z_]\w*)", sql)}  # values do not change the plan shape
                plan = [row[3] for row in c.execute("EXPLAIN QUERY PLAN " + sql, args)]
            except sqlite3.Error as e:
                fail("%s does not compile: %s" % (name, e)); continue
            used = set()                          # the indexes the plan really names: `USING [COVERING] INDEX name`, nothing else counts as "uses"
            for p in plan:
                for u_ in re.findall(r'USING (?:COVERING )?INDEX ("[^"]+"|\w+)', p): used.add(u_.strip('"'))
                m = re.match(r"(SCAN|SEARCH) (\w+|\"[^\"]+\")(?: AS (\w+))?( USING (?:COVERING )?INDEX \w+)?", p)
                auto = " USING AUTOMATIC " in p       # SEARCH ... USING AUTOMATIC [COVERING] INDEX builds a throwaway index: a full scan of the table on every execution
                if not m or (m.group(1) != "SCAN" and not auto): continue
                nm = m.group(2).strip('"').lower(); tab = ft.get(nm, nm)
                if exp.get("allow-scan") == "yes" or tab in scanok: continue
                if tab in hot and m.group(4) and exp.get("allow-index-scan") == "yes": continue
                fail("%s %s %s: %s" % (name, "builds an automatic index on (a scan per execution)" if auto else "scans", nm if nm == tab else "%s (alias of %s)" % (nm, tab), "; ".join(plan)))
            if exp.get("no-temp-btree") == "yes" and any("USE TEMP B-TREE FOR ORDER BY" in p for p in plan):
                fail("%s sorts in a temp b-tree: %s" % (name, "; ".join(plan)))
            for u in uses:
                if u not in used: fail("%s does not use index %s: %s" % (name, u, "; ".join(plan)))
    if fails: print("\n".join(fails)); sys.exit(1)
    print("explain-check: %d queries ok" % len(qs))


try: _gate()
except SystemExit: raise
except Exception as e:                    # a crash is a self-error (2), never confusable with findings (1) or a pass (0)
    print("explain-check: self-error: %s: %s" % (type(e).__name__, e)); sys.exit(2)
