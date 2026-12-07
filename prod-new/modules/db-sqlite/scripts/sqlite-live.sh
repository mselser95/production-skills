#!/usr/bin/env bash
# sqlite-live.sh - the stress demo with negative controls. No Docker: SQLite is in python3. It keeps the "live lane"
# (real files, real concurrent connections, real contention) apart from the hermetic check. Not run in CI.
#   sqlite-live.sh        exit 0 only if every positive case passes AND every negative control reproduces its failure
# Cases: A readers+writer with the canonical pragmas finish without SQLITE_BUSY; A2 four writers with BEGIN IMMEDIATE too;
# N1 busy_timeout=0 -> BUSY; N2 DEFERRED read-then-write upgrade -> BUSY that busy_timeout does not wait out (and the
# IMMEDIATE twin succeeds); N3 foreign_keys off lets an orphan in; B backup + restore drill under write load; C a cp of the
# live file under write load, then integrity_check (reported, not asserted).
export PYTHONDONTWRITEBYTECODE=1
set -uo pipefail
R=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/sqlite-live.XXXXXX"); trap 'rm -rf "$T"' EXIT
exec python3 -I -B - "$R" "$T" <<'PY'
import os, shutil, sqlite3, subprocess, sys, threading, time
R, T = sys.argv[1], sys.argv[2]; M = R + "/sqlite"
print("python3 sqlite3 links SQLite %s (module minimum 3.37.0, recommended >= 3.51.3)" % sqlite3.sqlite_version)
PR = [l.split("--")[0].strip() for l in open(M + "/pragmas.sql") if l.split("--")[0].strip()]
bad = []
def verdict(ok, label, detail=""):
    print("%s %s %s" % ("PASS" if ok else "FAIL", label, detail))
    if not ok: bad.append(label)
def fresh(name):
    db = "%s/%s.db" % (T, name)
    r = subprocess.run([sys.executable, "-I", "-B", M + "/bootstrap/migrate.py", db], capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    return db
def conn(db, pragmas=True, busy=None):
    c = sqlite3.connect(db, isolation_level=None, timeout=0, check_same_thread=False)
    if pragmas:
        for p in PR: c.execute(p).fetchall()
    if busy is not None: c.execute("PRAGMA busy_timeout = %d" % busy)
    return c
def count(db): return sqlite3.connect(db).execute("SELECT count(*) FROM items").fetchone()[0]
def ins(c, i):
    c.execute("INSERT INTO items (sku, qty, price_minor, currency, created_at) VALUES (?,?,?,?,?)",
              ("s-%d-%d" % (threading.get_ident(), i), 1, 100, "USD", 1700000000 + i))

def workload(db, readers, writers, secs, begin, busy, pragmas=True):
    errs, commits, stop = [], [0], threading.Event(); lk = threading.Lock()
    def w(k):
        c = conn(db, pragmas, busy); i = 0
        while not stop.is_set():
            try:
                c.execute(begin); ins(c, i); c.execute("COMMIT"); i += 1
                with lk: commits[0] += 1
            except sqlite3.OperationalError as e:
                with lk: errs.append(str(e))
                try: c.execute("ROLLBACK")
                except sqlite3.Error: pass
    def r():
        c = conn(db, pragmas, busy)
        while not stop.is_set():
            try: c.execute("SELECT count(*) FROM items").fetchone()
            except sqlite3.OperationalError as e:
                with lk: errs.append(str(e))
    ts = [threading.Thread(target=w, args=(k,)) for k in range(writers)] + [threading.Thread(target=r) for _ in range(readers)]
    [t.start() for t in ts]; time.sleep(secs); stop.set(); [t.join() for t in ts]
    return errs, commits[0]

# A / A2 positive
db = fresh("a"); t0 = time.time()
errs, n = workload(db, 4, 1, 3, "BEGIN IMMEDIATE", None)
verdict(not errs, "A  4 readers + 1 writer, canonical pragmas, no SQLITE_BUSY", "(%d commits in %.1fs = %d/s, errors %d)" % (n, time.time() - t0, n / 3, len(errs)))
db = fresh("a2"); errs, n = workload(db, 2, 4, 3, "BEGIN IMMEDIATE", None)
verdict(not errs, "A2 4 writers (BEGIN IMMEDIATE, busy_timeout 5000) + 2 readers, no SQLITE_BUSY", "(%d commits, errors %d)" % (n, len(errs)))

# N1 negative: busy_timeout = 0
db = fresh("n1"); a = conn(db); b = conn(db, busy=0)
a.execute("BEGIN IMMEDIATE"); t = time.time()
try: b.execute("BEGIN IMMEDIATE"); got = None
except sqlite3.OperationalError as e: got = str(e)
a.execute("ROLLBACK")
verdict(got is not None, "N1 negative control: busy_timeout=0 reproduces SQLITE_BUSY", "(%s after %.0f ms)" % (got, (time.time() - t) * 1000))
errs, n = workload(fresh("n1w"), 0, 4, 2, "BEGIN IMMEDIATE", 0)
print("INFO N1 workload with busy_timeout=0: %d commits, %d BUSY errors (informational, load dependent)" % (n, len(errs)))

# N2 negative: deferred upgrade
db = fresh("n2"); r_ = conn(db); w_ = conn(db)
r_.execute("BEGIN"); r_.execute("SELECT count(*) FROM items").fetchone()          # read snapshot opened
w_.execute("BEGIN IMMEDIATE"); ins(w_, 1); w_.execute("COMMIT")                   # another connection commits
t = time.time()
try: r_.execute("BEGIN" if False else "INSERT INTO items (sku, qty, price_minor, currency, created_at) VALUES ('x',1,1,'USD',1700000001)"); got = None
except sqlite3.OperationalError as e: got = str(e)
el = (time.time() - t) * 1000
try: r_.execute("ROLLBACK")
except sqlite3.Error: pass
verdict(got is not None and el < 1000, "N2 negative control: DEFERRED read-then-write fails although busy_timeout=5000", "(%s after %.0f ms, the 5000 ms timeout did not wait)" % (got, el))
# twin: the same interleaving, but the second connection takes the write lock FIRST (BEGIN IMMEDIATE): no snapshot to upgrade
r2_ = conn(db); w2_ = conn(db)
r2_.execute("BEGIN IMMEDIATE"); r2_.execute("SELECT count(*) FROM items").fetchone(); ins(r2_, 2); r2_.execute("COMMIT")
w2_.execute("BEGIN IMMEDIATE"); ins(w2_, 4); w2_.execute("COMMIT")
verdict(count(db) == 3, "N2 twin: BEGIN IMMEDIATE on both sides loses no write", "(rows %d, expected 3: the committed first insert plus two)" % count(db))
holder = conn(db); holder.execute("BEGIN IMMEDIATE")
threading.Timer(0.5, lambda: holder.execute("COMMIT")).start(); t = time.time(); before = count(db)
w2 = conn(db)
try: w2.execute("BEGIN IMMEDIATE"); ins(w2, 3); w2.execute("COMMIT"); werr = None
except sqlite3.OperationalError as e: werr = str(e)
verdict(werr is None and count(db) == before + 1, "N2 twin: BEGIN IMMEDIATE queues behind the lock holder and then succeeds (busy_timeout applies there)", "(error=%s, waited %.0f ms: informational)" % (werr, (time.time() - t) * 1000))

# N3 negative: foreign keys off
db = fresh("n3"); off = conn(db, pragmas=False); on = conn(db)
try: off.execute("INSERT INTO stock_moves (item_id, delta, reason, moved_at) VALUES (99999, 1, 'receive', 1700000000)"); orphan = True
except sqlite3.Error: orphan = False
fkc = len(off.execute("PRAGMA foreign_key_check").fetchall())
try: on.execute("INSERT INTO stock_moves (item_id, delta, reason, moved_at) VALUES (88888, 1, 'receive', 1700000000)"); refused = False
except sqlite3.IntegrityError: refused = True
verdict(orphan and refused, "N3 negative control: foreign_keys off lets an orphan in; the canonical connection refuses it", "(orphan accepted=%s, foreign_key_check rows=%d, canonical refused=%s)" % (orphan, fkc, refused))

# B backup + restore drill under load
db = fresh("b"); stop = threading.Event()
def bg():
    c = conn(db); i = 0
    while not stop.is_set():
        c.execute("BEGIN IMMEDIATE"); ins(c, i); c.execute("COMMIT"); i += 1
th = threading.Thread(target=bg); th.start(); time.sleep(0.5)
bk = T + "/bk.db"
r1 = subprocess.run(["bash", M + "/backup/backup.sh", db, bk], capture_output=True, text=True)
stop.set(); th.join()
r2 = subprocess.run(["bash", M + "/backup/restore-drill.sh", bk], capture_output=True, text=True)
verdict(r1.returncode == 0 and r2.returncode == 0, "B  online backup under write load + restore drill", "(%s | %s)" % (r1.stdout.strip()[:70] or r1.stderr.strip()[:80], r2.stdout.strip()[:60] or r2.stderr.strip()[:80]))

# C cp of a live database under write load (reported, not asserted)
db = fresh("c"); stop = threading.Event()
def bgw():
    c = conn(db); c.execute("PRAGMA wal_autocheckpoint = 100000")   # keep committed data in the WAL, like a busy service
    i = 0
    while not stop.is_set():
        c.execute("BEGIN IMMEDIATE")
        for _ in range(20): ins(c, i); i += 1
        c.execute("COMMIT")
th = threading.Thread(target=bgw); th.start(); time.sleep(0.5)
main_only_bad = both_bad = missing = 0; N = 20; lost = []
for k in range(N):
    cp = "%s/cp%d.db" % (T, k); shutil.copyfile(db, cp)                  # what `cp app.db backup.db` does
    try:
        cc = sqlite3.connect(cp); ok = [r[0] for r in cc.execute("PRAGMA integrity_check")] == ["ok"]; rows = cc.execute("SELECT count(*) FROM items").fetchone()[0]; cc.close()
    except sqlite3.Error: ok, rows = False, -1
    main_only_bad += (not ok); lost.append(rows)
    time.sleep(0.05)
stop.set(); th.join()
live_rows = sqlite3.connect(db).execute("SELECT count(*) FROM items").fetchone()[0]
empty = sum(1 for x in lost if x == 0); partial = sum(1 for x in lost if 0 < x < live_rows); unreadable = sum(1 for x in lost if x < 0)
print("INFO C  %d cp copies of the main file of a live WAL database: %d failed integrity_check (corrupt or unreadable, %d unreadable), "
      "%d passed but empty, %d passed with some rows; the live database ended with %d rows" % (N, main_only_bad, unreadable, empty, partial, live_rows))
print("INFO C  outcomes vary run to run: an old or empty snapshot, or a file that fails integrity_check. A copy that passes is still missing "
      "every commit that sat only in the -wal file. A file copy of a live database is never a backup.")

print("sqlite-live: %d failed" % len(bad) if bad else "sqlite-live: all positive cases passed and every negative control reproduced")
sys.exit(1 if bad else 0)
PY
