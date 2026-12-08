#!/usr/bin/env bash
# sqlite-check.sh - hermetic static gate for the db-sqlite module. bash + python3 standard library only: no docker, no
# network, a few seconds. SQLite ships with python3, so the query-plan gate runs here too.
#   sqlite-check.sh [--root MODULE_DIR] [--manifest] [--only RULE]     (MODULE_DIR holds module.json and sqlite/)
#   --only RULE runs just the work that rule needs and prints only that rule's findings (the selftest uses it for speed).
# One `FAIL <RULE>: ...` line per finding; exit 1 if any, else `FAIL 0`.
# Rules:
#   HYGIENE      no __pycache__, .pyc, database file (.db/.sqlite*), -wal/-shm/-journal, backup or editor leftover in the module tree
#   MODULE-JSON  module.json declares unit database/database/sqlite at path sqlite
#   PRAGMAS      pragmas.sql has every required pragma with an allowed value, and CLIENT.md has a "### name" section for each
#   The next four rules INTROSPECT a temp database the migrations were applied to (table_list, table_xinfo,
#   foreign_key_list, index_list, index_info, sqlite_schema.sql): quoting, schema prefixes, ALTER ADD COLUMN and
#   table-level constraints cannot hide a violation.
#   STRICT       every table is STRICT
#   FK           every foreign key (column or table level) has an explicit ON DELETE clause and a non-partial index (or the
#                INTEGER PRIMARY KEY) whose leading columns are the child columns
#   MONEY        no REAL/FLOAT/DOUBLE/NUMERIC/DECIMAL column whose name matches amount, price, px, total, cost, fee, balance,
#                money, cents, notional, payment, charge, tax, salary, wage, revenue, cash, funds, fare
#   TIME         a column named *_at/_on/_time/_date/_ts (or timestamp, created, updated, deleted) is INTEGER epoch seconds
#   MIGRATION    NNNN_name.sql numbering contiguous from 0001 without duplicates; no BEGIN/COMMIT/END/ROLLBACK/SAVEPOINT/RELEASE
#                or PRAGMA foreign_keys/user_version statement (tokenised: comments and strings ignored); every file is read as BYTES and
#                judged by migrate.validate_bytes, the code the runner runs at apply time (closed-world statement allowlist, BOM / control
#                characters / lone CR / unterminated comment refused, ledger and sqlite_* names refused); migrate.py keeps the
#                schema_migrations ledger with checksum, user_version and rebuild mode and runs each statement under the engine guard;
#                migrations apply to a fresh temp database
#   EXPLAIN      every queries/X.sql has X.expect and gates/explain-check.py passes (aliases resolved, `uses:` mandatory, existing AND named
#                by the plan, an automatic index counts as a scan, every table seeded by introspection) on a freshly migrated temp
#                database; a gate that crashed or exited 0 without its `explain-check: N queries ok` line is a FAIL
#   BACKUP       comments stripped: backup.sh CALLS .backup( or VACUUM INTO, writes DB.backup-stamp, and no backup script uses
#                cp/rsync/cat/dd/tar/shutil/open-and-read on the database; the drill runs integrity_check + foreign_key_check + counts
#   METRICS      every name in required-metrics.txt is emitted by collect.py or marked application-side, and is named by an
#                alert or the RUNBOOK; every metric an alert uses is in required-metrics.txt
#   ALERT        each alert has severity, summary, description, runbook
#   ALERT-TEST   each alert has a test where it fires and one where it stays quiet
#   RUNBOOK      each alert's runbook anchor is a heading of RUNBOOK.md
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
R=$(cd "$(dirname "$0")/.." && pwd)
ONLY=""; MANIFEST=""; BATCH=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --root) [ "$#" -ge 2 ] || { echo "usage: sqlite-check.sh [--root MODULE_DIR] [--manifest] [--only RULE]" >&2; exit 2; }; R=$(cd "$2" && pwd); shift 2 ;;
    --manifest) MANIFEST=1; shift ;;
    --only) [ "$#" -ge 2 ] || { echo "usage: sqlite-check.sh [--root MODULE_DIR] [--manifest] [--only RULE]" >&2; exit 2; }; ONLY=$2; shift 2 ;;
    --batch) [ "$#" -ge 2 ] || { echo "usage: sqlite-check.sh --batch FILE" >&2; exit 2; }; BATCH=$2; shift 2 ;;
    *) echo "usage: sqlite-check.sh [--root MODULE_DIR] [--manifest] [--only RULE] | --batch FILE" >&2; exit 2 ;;
  esac
done
export SQLITE_CHECK_ONLY=$ONLY SQLITE_CHECK_MANIFEST=$MANIFEST
# The check itself is the python text SRC. Normal run: `python3 -c SRC ROOT`. --batch FILE (lines `ROOT<TAB>MANIFEST<TAB>ONLY`, the selftest's
# speed path): ONE interpreter runs SRC once per line, in a fresh namespace with its own env, stdout captured; the output per line is
# `### ROOT rc` followed by that run's lines, so a verdict is the same text a separate process would have printed.
IFS= read -r -d '' SRC <<'PY'
import glob, json, os, re, shutil, subprocess, sys, tempfile
R = sys.argv[1]; M = R + "/sqlite"; O = M + "/observability"
fails = []
ONLY = os.environ.get("SQLITE_CHECK_ONLY", "")
def want(*rules): return not ONLY or ONLY in rules
def fail(rule, msg): fails.append("FAIL %s: %s" % (rule, msg))
def rd(p):
    try: return open(p, encoding="utf-8").read()
    except OSError: fail("MISSING", p[len(R)+1:]); return ""

# HYGIENE
for dp, dn, fn in os.walk(R):
    for n in dn + fn:
        if n == "__pycache__" or re.search(r"(\.pyc|\.db|\.sqlite3?|-wal|-shm|-journal|\.bak|\.orig|\.partial|\.counts|\.integrity|\.backup-stamp|~)$", n):
            fail("HYGIENE", "%s does not belong in the tree" % os.path.relpath(os.path.join(dp, n), R))

# MODULE-JSON

# --manifest: module.json at a module root is never placed by the assembler, so the manifest rule belongs to the module tree only.
# The module's own selftest passes --manifest; the shipped Makefile targets (what a generated repo runs) do not.
if os.environ.get("SQLITE_CHECK_MANIFEST"):
    try:
        mj = json.loads(rd(R + "/module.json")); u = mj["units"][0]
        if (mj.get("unit_kind"), u.get("kind"), u.get("language"), u.get("path")) != ("database", "database", "sqlite", "sqlite"):
            fail("MODULE-JSON", "unit must be database/database/sqlite path sqlite")
    except Exception as e: fail("MODULE-JSON", "unreadable: %s" % e)
# An assembled monorepo has repo.yaml at its root: its unit entry must be this unit.
if os.path.isfile(R + "/repo.yaml"):
    sys.dont_write_bytecode = True; sys.path.insert(0, R + "/scripts")
    try: import repo_units
    except Exception as e: repo_units = None; fail("REPO-YAML", "scripts/repo_units.py is missing or unreadable (%s); a repo.yaml cannot be checked without it" % e)
    if repo_units is not None:
        try:
            if not repo_units.registered(rd(R + "/repo.yaml"), {"id": "sqlite", "kind": "database", "language": "sqlite", "path": "sqlite"}):
                fail("REPO-YAML", "repo.yaml has no unit sqlite database/database/sqlite path sqlite")
        except repo_units.RepoYamlError as e: fail("REPO-YAML", "repo.yaml refused: %s" % e)

# PRAGMAS
def num(v):
    try: return int(v)
    except ValueError: return None
ALLOWED = {
    "journal_mode": lambda v: v == "WAL", "synchronous": lambda v: v in ("NORMAL", "FULL"),
    "foreign_keys": lambda v: v == "ON", "busy_timeout": lambda v: num(v) is not None and 1000 <= num(v) <= 60000,
    "temp_store": lambda v: v == "MEMORY", "cache_size": lambda v: num(v) is not None and num(v) < 0,
    "mmap_size": lambda v: num(v) is not None and num(v) >= 0, "wal_autocheckpoint": lambda v: num(v) is not None and num(v) > 0,
    "journal_size_limit": lambda v: num(v) is not None and num(v) > 0, "trusted_schema": lambda v: v == "OFF",
    "secure_delete": lambda v: v in ("ON", "FAST", "OFF")}
got = {}
for l in rd(M + "/pragmas.sql").splitlines():
    s = l.split("--")[0].strip()
    if not s: continue
    m = re.match(r"^PRAGMA\s+(\w+)\s*=\s*(\S+?);$", s)
    if not m: fail("PRAGMAS", "pragmas.sql: cannot parse `%s`" % s); continue
    got[m.group(1)] = m.group(2).upper() if not re.match(r"^-?\d+$", m.group(2)) else m.group(2)
client = rd(M + "/CLIENT.md"); heads = set(re.findall(r"^###\s+(\w+)\s*$", client, re.M))
for k, ok in ALLOWED.items():
    if k not in got: fail("PRAGMAS", "pragmas.sql lacks %s" % k)
    elif not ok(got[k]): fail("PRAGMAS", "%s = %s is not an allowed value" % (k, got[k]))
    if k not in heads: fail("PRAGMAS", "CLIENT.md has no `### %s` section" % k)
for k in got:
    if k not in ALLOWED: fail("PRAGMAS", "pragmas.sql sets %s which the contract does not know" % k)

# migrations: static rules through the runner's own tokenizer, then APPLY them to a temp database and INTROSPECT the result
# (PRAGMA table_list / table_xinfo / foreign_key_list / index_list / index_info and sqlite_schema.sql), so quoting,
# schema prefixes, ALTER ... ADD COLUMN and table-level constraints cannot hide anything.
sys.path.insert(0, M + "/bootstrap")
import migrate, sqlite3
mig = sorted(glob.glob(M + "/migrations/*.sql"))
nums = []
for f in mig:
    mm = re.match(r"^(\d{4})_[a-z0-9_]+\.sql$", os.path.basename(f))
    if not mm: fail("MIGRATION", "bad file name %s (want NNNN_name.sql)" % os.path.basename(f))
    else: nums.append(int(mm.group(1)))
    try: raw = open(f, "rb").read()      # the BYTES the runner executes, strictly decoded: rd() reads text with newline translation, which would hide a lone CR
    except OSError as e: fail("MIGRATION", "%s is unreadable: %s" % (os.path.basename(f), e)); continue
    for pr in migrate.validate_bytes(raw): fail("MIGRATION", "%s: %s" % (os.path.basename(f), pr))
if len(set(nums)) != len(nums): fail("MIGRATION", "duplicate migration number")
if nums != list(range(1, len(nums) + 1)) or not nums: fail("MIGRATION", "numbers must be contiguous from 0001, got %s" % nums)
mp = rd(M + "/bootstrap/migrate.py")
for need in ("CREATE TABLE IF NOT EXISTS schema_migrations", "checksum", "PRAGMA user_version", "foreign_key_check", "integrity_check", "BEGIN IMMEDIATE", "-- migrate: rebuild", "conn.set_authorizer(guard)", "plan_bytes(raw)"):
    if need not in mp: fail("MIGRATION", "bootstrap/migrate.py lacks `%s` (ledger/checksum/user_version/after-checks/rebuild mode)" % need)
MONEY_RE = re.compile(r"amount|price|\bpx\b|_px|px_|total|cost|fee|balance|money|cents|notional|payment|charge|tax|salary|wage|revenue|cash|funds|fare", re.I)
TIME_RE = re.compile(r"(_at|_on|_time|_date|_ts)$|^(timestamp|created|updated|deleted)$", re.I)
tdir = tempfile.mkdtemp(prefix="sqlite-check."); tdb = tdir + "/t.db"
NEED = want("STRICT", "FK", "MONEY", "TIME", "MIGRATION")
r = None if not NEED else subprocess.run([sys.executable, "-I", "-B", M + "/bootstrap/migrate.py", tdb, "--dir", M + "/migrations", "--pragmas", M + "/pragmas.sql"], capture_output=True, text=True)
if r is None: pass
elif r.returncode != 0:
    fail("MIGRATION", "migrations do not apply to a fresh database: %s" % (r.stderr or r.stdout).strip()[:200])
else:
    c = sqlite3.connect(tdb)
    if not c.execute("SELECT 1 FROM sqlite_schema WHERE name='schema_migrations'").fetchone(): fail("MIGRATION", "ledger table schema_migrations absent after migrating")
    for (schema, name, typ, ncol, wr, strict) in c.execute("PRAGMA table_list").fetchall():
        if schema != "main" or typ != "table" or name.startswith("sqlite_"): continue
        qn = '"%s"' % name
        if not strict: fail("STRICT", "table %s is not STRICT" % name)
        sqltext = c.execute("SELECT sql FROM sqlite_schema WHERE name=?", (name,)).fetchone()[0]
        tk = [t[1].upper() for t in migrate.tokens(sqltext) if t[0] == "w"]
        on_delete = sum(1 for k in range(len(tk) - 1) if tk[k] == "ON" and tk[k + 1] == "DELETE")
        xi = c.execute("PRAGMA table_xinfo(%s)" % qn).fetchall()
        for (cid, cn, ct, nn, dv, pk, hid) in xi:
            if re.search(r"REAL|FLOA|DOUB|NUMERIC|DECIMAL", (ct or "").upper()) and MONEY_RE.search(cn):
                fail("MONEY", "%s.%s is %s: store integer minor units" % (name, cn, ct))
            if TIME_RE.search(cn) and (ct or "").upper() not in ("INTEGER", "INT"):
                fail("TIME", "%s.%s is %s: time columns are INTEGER epoch seconds" % (name, cn, ct or "untyped"))
        fks = {}
        for (fid, seq, ptab, frm, to, onu, ond, mt) in c.execute("PRAGMA foreign_key_list(%s)" % qn).fetchall(): fks.setdefault(fid, []).append((seq, frm))
        if on_delete < len(fks): fail("FK", "table %s has %d foreign key(s) but only %d explicit ON DELETE clause(s)" % (name, len(fks), on_delete))
        pkcols = [x for x in xi if x[5] > 0]
        covers = []
        if len(pkcols) == 1 and (pkcols[0][2] or "").upper() == "INTEGER": covers.append([pkcols[0][1]])
        for (_i, iname, uniq, origin, partial) in c.execute("PRAGMA index_list(%s)" % qn).fetchall():
            if partial: continue
            covers.append([r_[2] for r_ in sorted(c.execute('PRAGMA index_info("%s")' % iname).fetchall())])
        for fid, parts in fks.items():
            cols = [f for _, f in sorted(parts)]
            if not any(len(cv) >= len(cols) and None not in cv[:len(cols)] and set(cv[:len(cols)]) == set(cols) for cv in covers):
                fail("FK", "%s(%s) is a foreign key with no non-partial index starting on those columns" % (name, ", ".join(cols)))
    c.close()
shutil.rmtree(tdir, ignore_errors=True)

# EXPLAIN
for q in sorted(glob.glob(M + "/queries/*.sql")):
    if not os.path.exists(q[:-4] + ".expect"): fail("EXPLAIN", "%s has no .expect file" % os.path.basename(q))
r = subprocess.run([sys.executable, "-I", "-B", M + "/gates/explain-check.py", "--module-dir", M], capture_output=True, text=True) if want("EXPLAIN") else None
if r is not None and r.returncode != 0:
    ls_ = (r.stdout + r.stderr).strip().splitlines()[:8]
    for l in ls_: fails.append(l if l.startswith("FAIL ") else "FAIL EXPLAIN: " + l)
    if not any(l.startswith("FAIL ") for l in ls_): fail("EXPLAIN", "explain-check exited %d without a verdict (a crashed or killed gate is not a pass)" % r.returncode)
elif r is not None:
    nq_ = len(glob.glob(M + "/queries/*.sql")); out_ = r.stdout.strip().splitlines()
    if not out_ or out_[-1] != "explain-check: %d queries ok" % nq_: fail("EXPLAIN", "explain-check exited 0 without its verdict line `explain-check: %d queries ok` (a gate that did not run is not a pass)" % nq_)

# BACKUP: comments stripped, so a mention in a comment proves nothing; code must call the API and must not copy the file
def code(t): return "\n".join(re.sub(r"(^|\s)#.*$", "", l) for l in t.splitlines())
bs = glob.glob(M + "/backup/*.sh")
if not bs: fail("BACKUP", "no backup scripts")
for f in bs:
    for n, l in enumerate(code(rd(f)).splitlines(), 1):
        if re.search(r"(^|[;&|(]\s*|\s)(?:\S*/)?(cp|rsync|cat|dd|tar|scp|install|ditto|mv)\s", l.strip()) and not l.lstrip().startswith(("echo", "[")):
            fail("BACKUP", "%s:%d copies a file: %s" % (os.path.basename(f), n, l.strip()[:60]))
        if re.search(r"shutil\.|copyfile|os\.(link|symlink|sendfile|rename)|open\(\s*(src|db|sys\.argv\[1\])", l):
            fail("BACKUP", "%s:%d reads or copies the database file directly: %s" % (os.path.basename(f), n, l.strip()[:60]))
bt = code(rd(M + "/backup/backup.sh"))
if not re.search(r"\.backup\(", bt) and "VACUUM INTO" not in bt: fail("BACKUP", "backup.sh code calls neither the backup API nor VACUUM INTO")
if ".backup-stamp" not in bt: fail("BACKUP", "backup.sh does not write DB.backup-stamp (the freshness metric reads it)")
rt = code(rd(M + "/backup/restore-drill.sh"))
if "integrity_check" not in rt or "foreign_key_check" not in rt or ".counts" not in rt:
    fail("BACKUP", "restore-drill.sh must run integrity_check and foreign_key_check and compare row counts")

# alerts
rules = rd(O + "/alerts/sqlite.rules.yml"); tests = rd(O + "/alerts/sqlite.rules.test.yml"); rb = rd(O + "/RUNBOOK.md")
collector = rd(O + "/collect.py")
req = {}
for l in rd(O + "/required-metrics.txt").splitlines():
    if l.strip() and not l.lstrip().startswith("#"):
        req[l.split("#")[0].split()[0]] = "application-side" in l
anchors = set(re.sub(r"[^a-z0-9 -]", "", h.strip().lower()).replace(" ", "-") for h in re.findall(r"^#+\s+(.*)$", rb, re.M))
blocks = re.split(r"^\s*-\s*alert:\s*", rules, flags=re.M)[1:]
names = []; used = set()
for b in blocks:
    name = b.split()[0]; names.append(name)
    ex = re.findall(r"^\s*expr:\s*(.*)$", b, re.M)
    if len(ex) != 1 or ex[0].strip() in ("", "|", ">"): fail("ALERT", "%s: expr must be one line" % name); continue
    for mt in re.findall(r"\b(?:app_)?sqlite_[A-Za-z0-9_]+", ex[0]):
        used.add(mt)
        if mt not in req: fail("METRICS", "%s uses %s which is not in required-metrics.txt" % (name, mt))
    for a in ("severity", "summary", "description", "runbook"):
        if not re.search(r"^\s*%s:\s*\S" % a, b, re.M): fail("ALERT", "%s lacks %s" % (name, a))
    rbk = re.search(r"runbook:\s*\"?[^\"#\s]*#([a-z0-9-]+)", b)
    if not rbk or rbk.group(1) not in anchors: fail("RUNBOOK", "%s: runbook anchor is not a heading of RUNBOOK.md" % name)
for mt, app in req.items():
    if not app and not re.search(r"\bg\(\s*\"%s\"" % re.escape(mt), code(collector)): fail("METRICS", "%s is not emitted by collect.py and not marked application-side" % mt)
    if mt not in used and mt not in rb: fail("METRICS", "%s is named by no alert and no RUNBOOK section" % mt)
def alert_cases(src):
    """(alertname, state) per alert_rule_test item, keys in any order; state is quiet (`[]`, `[ ]`, comment cut first), fire (a non-empty flow
    list, or a block list under the key, also with a comment on the key line) or undecl (omitted key, bare key, null, ~: the pinned rule tool
    reads all of them like `[]`, the module wants the case stated). Guards honest drift, not an evasive author."""
    tl = []
    for x in src.splitlines():
        if x.strip() and not x.lstrip().startswith("#"):
            t = re.sub(r"(^|\s)#.*", "", x).strip()
            if t: tl.append((len(x) - len(x.lstrip()), t))
    out, i = [], 0
    while i < len(tl):
        if tl[i][1] != "alert_rule_test:" or i + 1 >= len(tl) or not re.match(r"-(\s|$)", tl[i + 1][1]):
            i += 1; continue
        ii, k, items = tl[i + 1][0], i + 1, []
        while k < len(tl):
            ind, tx = tl[k]
            dash = re.match(r"-(\s|$)", tx) is not None
            if ind < ii or (ind == ii and not dash): break
            if ind == ii and dash: items.append([])
            items[-1].append(k); k += 1
        for it in items:
            name, state, kc = None, "undecl", ii + 2
            for k2 in it:
                ind, tx = tl[k2]
                if k2 == it[0]:
                    m = re.match(r"-\s*", tx); kc = ii + m.end(); tx, ind = tx[m.end():], kc
                if ind != kc: continue
                m = re.fullmatch(r"alertname:\s*(\S+)", tx)
                if m: name = m.group(1).strip("\"'")
                if tx.startswith("exp_alerts:"):
                    rest = tx[len("exp_alerts:"):].strip()
                    nxt = tl[k2 + 1] if k2 + 1 < len(tl) else (0, "")
                    if re.fullmatch(r"\[\s*\]", rest): state = "quiet"
                    elif rest.startswith("["): state = "fire"
                    elif rest == "" and re.match(r"-(\s|$)", nxt[1]) and nxt[0] >= kc: state = "fire"
                    else: state = "undecl"
            if name is not None: out.append((name, state))
        i = k
    return out
ac_ = alert_cases(tests)
cases = [(an_, st_ == "quiet") for an_, st_ in ac_ if st_ != "undecl"]
for an_ in sorted({an_ for an_, st_ in ac_ if st_ == "undecl"}): fail("ALERT-TEST", "the alert_rule_test for %s has no exp_alerts value in sqlite.rules.test.yml (omitted, bare, null and ~ all read as []): add `exp_alerts: []` (a quiet case) or `exp_alerts:` with the expected alerts (a firing case)" % an_)
for n in names:
    if not any(a == n and not q for a, q in cases): fail("ALERT-TEST", "%s has no test where it fires" % n)
    if not any(a == n and q for a, q in cases): fail("ALERT-TEST", "%s has no test where it stays quiet" % n)
    if not re.search(r"^##\s+%s\s*$" % n, rb, re.M): fail("RUNBOOK", "%s has no `## %s` section" % (n, n))

if ONLY: fails = [f for f in fails if f.startswith("FAIL %s:" % ONLY)]
if fails:
    print("\n".join(fails)); print("FAIL %d" % len(fails)); sys.exit(1)
print("FAIL 0")
PY
DRV='import contextlib, io, os, sys
src, lst = sys.argv[1], sys.argv[2]
code = compile(src, "sqlite-check", "exec")
FORK = 1   # each line runs in its OWN child process: nothing it imports, patches, sets or changes can reach the next line
def one(root, man, only):
    os.environ["SQLITE_CHECK_ONLY"] = only; os.environ["SQLITE_CHECK_MANIFEST"] = man
    sys.argv = ["-c", root]; buf = io.StringIO(); rc = 0
    with contextlib.redirect_stdout(buf):
        try: exec(code, {"__name__": "__main__"})
        except SystemExit as e: rc = e.code or 0
        except Exception as x: rc = 99; print("FAIL CHECK-CRASH: %r" % x)
    return rc, buf.getvalue()
for ln in open(lst):
    root, man, only = ln.rstrip("\n").split("\t")
    if FORK:
        rd_, wr_ = os.pipe(); pid = os.fork()
        if pid == 0:
            try:
                os.close(rd_); rc, txt = one(root, man, only)
                with os.fdopen(wr_, "wb") as f_: f_.write(("%s\n%s" % (rc, txt)).encode("utf-8", "replace"))
            finally: os._exit(0)
        os.close(wr_)
        with os.fdopen(rd_, "rb") as f_: raw = f_.read()
        _, st = os.waitpid(pid, 0)
        head, _, body = raw.decode("utf-8", "replace").partition("\n")
        if st != 0 or not head:
            rc, txt = 98, "FAIL CHECK-CRASH: the child for this line died (wait status %d) without a result\n" % st
        else: rc, txt = head, body
    else: rc, txt = one(root, man, only)
    print("### %s %s" % (root, rc)); print(txt, end="")'
if [ -n "$BATCH" ]; then exec python3 -I -B -c "$DRV" "$SRC" "$BATCH"; fi
exec python3 -I -B -c "$SRC" "$R"
