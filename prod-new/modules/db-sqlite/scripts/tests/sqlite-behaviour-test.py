#!/usr/bin/env python3
"""sqlite-behaviour-test.py [GROUP...]: behaviour tests for bootstrap/migrate.py, observability/collect.py and
gates/explain-check.py (stdlib only). Groups: rebuild drop refuse race collector seed policy (default: all); `group:key` runs one scenario (race:two race:hook race:retry race:eight race:park seed:hard seed:unseedable seed:plan seed:scanok).
Each case prints `PASS name` or `FAIL name: why`; the last line is `behaviour: N ok, M failed`; exit 1 on any failure."""
import hashlib, importlib.util, os, re, shutil, sqlite3, subprocess, sys, tempfile, time

sys.dont_write_bytecode = True
MOD = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
M = MOD + "/sqlite"
_args = sys.argv[1:] or ["rebuild", "drop", "refuse", "race", "collector", "seed", "policy"]
GROUPS = {a for a in _args if ":" not in a} | {a.split(":")[0] for a in _args}
KEYS = {tuple(a.split(":")) for a in _args if ":" in a}
def W(g, k): return g in _args or (g, k) in KEYS
ok = bad = 0
def case(name, cond, why=""):
    global ok, bad
    if cond: ok += 1; print("PASS", name)
    else: bad += 1; print("FAIL %s: %s" % (name, why))
def run(args, **kw): return subprocess.run([sys.executable, "-I", "-B"] + args, capture_output=True, text=True, **kw)
def fingerprint(db):
    c = sqlite3.connect(db); h = hashlib.sha256(); h.update("\n".join(c.iterdump()).encode()); c.close(); return h.hexdigest()
def migrate(db, mdir):
    """In-process run of bootstrap/migrate.py main(): same code path, no interpreter start-up per call."""
    import contextlib, io, types
    so, se = io.StringIO(), io.StringIO(); rc = 0
    with contextlib.redirect_stdout(so), contextlib.redirect_stderr(se):
        try: rc = migmod.main([db, "--dir", mdir, "--pragmas", M + "/pragmas.sql"])
        except SystemExit as e:
            rc = 1
            if isinstance(e.code, str): print(e.code, file=se)
        except sqlite3.Error as e: rc = 1; print("migrate: database error: %s" % e, file=se)
    return types.SimpleNamespace(returncode=rc, stdout=so.getvalue(), stderr=se.getvalue())
def out(r): return r.stderr + r.stdout
def count(db, t):
    c = sqlite3.connect(db); n = c.execute("SELECT count(*) FROM %s" % t).fetchone()[0]; c.close(); return n
def mkdir(td):
    d = tempfile.mkdtemp(dir=td); mdir = d + "/m"; shutil.copytree(M + "/migrations", mdir, ignore=shutil.ignore_patterns("__pycache__")); return d, mdir
def seeded(td, extra, items=1, moves=5):
    d, mdir = mkdir(td); db = d + "/t.db"; assert migrate(db, mdir).returncode == 0
    c = sqlite3.connect(db); c.execute("PRAGMA foreign_keys=ON")
    for k in range(items):
        c.execute("INSERT INTO items (sku, qty, price_minor, currency, created_at) VALUES (?,?,1,'USD',1700000000)", ("a%d" % k, 1 if k == 0 else 0))
    for i in range(moves): c.execute("INSERT INTO stock_moves (item_id, delta, reason, moved_at) VALUES (1,1,'receive',1700000000)")
    c.commit(); c.close()
    for name, text in extra.items(): open(mdir + "/" + name, "w").write(text)
    return db, mdir
RUNNER = MOD + "/scripts/tests/sqlite-migrate-runner.py"
def traced(rf, db, mdir):
    """argv that runs the UNMODIFIED migrator under the statement-trace runner, which writes rf (BEGIN seen) and rf.locked (lock held)."""
    return [sys.executable, "-I", "-B", RUNNER, rf, M + "/bootstrap/migrate.py", db, "--dir", mdir, "--pragmas", M + "/pragmas.sql"]
def wait_ready(files, ps, limit=60.0):
    """Bounded wait until every ready file exists. Returns "" or a clear reason (timeout, or a child that died first)."""
    t_end = time.time() + limit
    while not all(os.path.exists(f) for f in files):
        if any(p.poll() is not None for p in ps): return "a child exited before signalling ready"
        if time.time() > t_end: return "timeout after %d s: not every child signalled ready (%s)" % (limit, [os.path.basename(f) for f in files if not os.path.exists(f)])
        time.sleep(0.005)
    return ""
def load(path, name):
    sp = importlib.util.spec_from_file_location(name, path); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m); return m

REBUILD = """CREATE TABLE items_new (
  id INTEGER PRIMARY KEY, sku TEXT NOT NULL CHECK (length(sku) BETWEEN 1 AND 64), qty INTEGER NOT NULL CHECK (qty >= 0),
  price_minor INTEGER NOT NULL CHECK (price_minor >= 0), currency TEXT NOT NULL CHECK (length(currency) = 3),
  created_at INTEGER NOT NULL CHECK (created_at > 0), note TEXT) STRICT;
INSERT INTO items_new (id, sku, qty, price_minor, currency, created_at) SELECT id, sku, qty, price_minor, currency, created_at FROM items%s;
DROP TABLE items;
ALTER TABLE items_new RENAME TO items;
CREATE UNIQUE INDEX items_sku_uq ON items (sku);
CREATE INDEX items_instock_created ON items (created_at DESC) WHERE qty > 0;
CREATE INDEX items_created_day ON items ((created_at / 86400));
"""
BARRIER = "import os, runpy, sys, time\nopen(sys.argv[2], 'w').close()\nwhile not os.path.exists(sys.argv[1]): time.sleep(0.0005)\nsys.argv = sys.argv[3:]\nrunpy.run_path(sys.argv[0], run_name='__main__')"
migmod = load(M + "/bootstrap/migrate.py", "migmod")

with tempfile.TemporaryDirectory() as td:
    if "rebuild" in GROUPS:
        db, mdir = seeded(td, {"0004_items_v2.sql": REBUILD % ""}); before = fingerprint(db)
        r = migrate(db, mdir)
        case("rebuild-normal-mode-refused", r.returncode != 0 and "rebuild" in out(r).lower(), "rc=%d %s" % (r.returncode, out(r)[:120]))
        case("rebuild-normal-mode-children-survive", count(db, "stock_moves") == 5, "stock_moves has %d rows" % count(db, "stock_moves"))
        case("rebuild-normal-mode-db-unchanged", fingerprint(db) == before, "database changed")
        db, mdir = seeded(td, {"0004_items_v2.sql": "-- migrate: rebuild\n" + REBUILD % ""})
        r = migrate(db, mdir)
        case("rebuild-mode-applies", r.returncode == 0, out(r)[:150])
        case("rebuild-mode-5-rows-survive", count(db, "stock_moves") == 5 and count(db, "items") == 1, "stock_moves=%d" % count(db, "stock_moves"))
        c = sqlite3.connect(db)
        case("rebuild-mode-fk-intact", c.execute("PRAGMA foreign_key_check").fetchall() == [] and c.execute("PRAGMA user_version").fetchone()[0] == 4, "fk check or user_version")
        case("rebuild-mode-ledger", c.execute("SELECT count(*) FROM schema_migrations").fetchone()[0] == 4, "ledger rows"); c.close()
        db, mdir = seeded(td, {"0004_orphan.sql": "-- migrate: rebuild\nINSERT INTO stock_moves (item_id, delta, reason, moved_at) VALUES (999, 1, 'receive', 1700000000);\n"}); before = fingerprint(db)
        r = migrate(db, mdir)
        case("rebuild-orphaning-fails", r.returncode != 0, "rc=%d %s" % (r.returncode, out(r)[:120]))
        case("rebuild-orphaning-leaves-db-unchanged", fingerprint(db) == before, "database changed")
        db, mdir = seeded(td, {"0004_wipe.sql": "-- migrate: rebuild\n-- migrate: may-delete items\nDELETE FROM items;\n"})
        c = sqlite3.connect(db); c.execute("CREATE TRIGGER items_wipe AFTER DELETE ON items BEGIN DELETE FROM stock_moves; END"); c.commit(); c.close()
        before = fingerprint(db); r = migrate(db, mdir)
        case("rebuild-silent-loss-in-unnamed-table-fails", r.returncode != 0 and "stock_moves" in out(r), "rc=%d %s" % (r.returncode, out(r)[:120]))
        case("rebuild-silent-loss-leaves-db-unchanged", fingerprint(db) == before, "database changed")
        # a copy that filters rows loses data even though the rebuilt table is named
        db, mdir = seeded(td, {"0004_filter.sql": "-- migrate: rebuild\n" + REBUILD % " WHERE qty > 0"}, items=2, moves=0); before = fingerprint(db)
        r = migrate(db, mdir)
        case("rebuild-named-table-loss-fails", r.returncode != 0 and "items" in out(r) and "lost rows" in out(r), "rc=%d %s" % (r.returncode, out(r)[:140]))
        case("rebuild-named-table-loss-leaves-db-unchanged", fingerprint(db) == before, "database changed")
        db, mdir = seeded(td, {"0004_filter.sql": "-- migrate: rebuild\n-- migrate: may-delete items\n" + REBUILD % " WHERE qty > 0"}, items=2, moves=0)
        r = migrate(db, mdir)
        case("rebuild-declared-loss-allowed", r.returncode == 0 and count(db, "items") == 1, "rc=%d %s" % (r.returncode, out(r)[:140]))

    if "drop" in GROUPS:
        for spelling in ('DROP TABLE items', 'DROP TABLE IF EXISTS items', 'drop table "items"', "DROP TABLE [items]", "DROP TABLE `items`",
                         "DROP TABLE main.items", 'DROP TABLE IF EXISTS main."items"', "DROP TABLE IF EXISTS [main].[items] ;"):
            case("drop-parse " + spelling, migmod.dropped_tables(spelling) == ["items"], str(migmod.dropped_tables(spelling)))
        case("drop-parse-ignores-strings-comments", migmod.dropped_tables("SELECT 'DROP TABLE x'; -- DROP TABLE y\n/* DROP TABLE z */ SELECT 1;") == [], "found one")
        for spelling in ("DROP TABLE IF EXISTS items", 'DROP TABLE "items"', "DROP TABLE main.items"):
            db, mdir = seeded(td, {"0004_drop.sql": spelling + ";\n"}); before = fingerprint(db)
            r = migrate(db, mdir)
            case("drop-referenced-refused " + spelling, r.returncode != 0 and "rebuild" in out(r).lower(), "rc=%d %s" % (r.returncode, out(r)[:120]))
            case("drop-referenced-children-survive " + spelling, count(db, "stock_moves") == 5 and fingerprint(db) == before, "stock_moves=%d" % count(db, "stock_moves"))
        # first line only: no child rows exist, so only the parse can know the drop is dangerous
        db, mdir = seeded(td, {"0004_drop.sql": "DROP TABLE IF EXISTS items;\n"}, moves=0)
        r = migrate(db, mdir)
        case("drop-referenced-without-child-rows-refused", r.returncode != 0 and "rebuild" in out(r).lower(), "rc=%d %s" % (r.returncode, out(r)[:120]))
        # second line only: a cascade that no DROP statement announces
        db, mdir = seeded(td, {"0004_del.sql": "DELETE FROM items;\n"}); before = fingerprint(db)
        r = migrate(db, mdir)
        case("normal-mode-silent-cascade-fails", r.returncode != 0 and "stock_moves" in out(r), "rc=%d %s" % (r.returncode, out(r)[:120]))
        case("normal-mode-silent-cascade-leaves-db-unchanged", fingerprint(db) == before and count(db, "stock_moves") == 5, "database changed")
        for nm, sqltext in (("g1-update-exempts-nothing", "UPDATE stock_moves SET reason = reason WHERE 0;\nDELETE FROM items WHERE id = 1;\n"),
                            ("g3-subquery-exempts-nothing", "DELETE FROM items WHERE id = 1 OR id IN (SELECT item_id FROM stock_moves WHERE 0);\n"),
                            ("g4-comment-exempts-nothing", "-- stock_moves\nDELETE FROM items WHERE id = 1;\n"),
                            ("g5-delete-alone-names-the-child", "DELETE FROM items WHERE id = 1;\n")):
            db, mdir = seeded(td, {"0004_x.sql": sqltext}, items=3, moves=5); before = fingerprint(db)
            r = migrate(db, mdir)
            case("loss-" + nm, r.returncode != 0 and "stock_moves" in out(r) and "may-delete stock_moves" in out(r), "rc=%d %s" % (r.returncode, out(r)[:140]))
            case("loss-" + nm + "-db-identical", fingerprint(db) == before and count(db, "stock_moves") == 5 and count(db, "items") == 3, "database changed")
        db, mdir = seeded(td, {"0004_x.sql": "-- migrate: may-delete stock_moves\nDELETE FROM items WHERE id = 1;\n"}, items=3, moves=5); r = migrate(db, mdir)
        case("loss-declared-in-normal-mode-passes", r.returncode == 0 and count(db, "items") == 2 and count(db, "stock_moves") == 0, "rc=%d %s" % (r.returncode, out(r)[:140]))
        db, mdir = seeded(td, {"0004_x.sql": "DELETE FROM stock_moves;\n"}, items=3, moves=5); r = migrate(db, mdir)
        case("loss-direct-target-alone-passes", r.returncode == 0 and count(db, "stock_moves") == 0, "rc=%d %s" % (r.returncode, out(r)[:140]))
        db, mdir = seeded(td, {"0004_x.sql": "WITH d AS (SELECT 1) DELETE FROM main.\"stock_moves\" WHERE id > 2;\n"}, items=3, moves=5); r = migrate(db, mdir)
        case("loss-cte-prefix-target-is-the-delete-table", r.returncode == 0 and count(db, "stock_moves") == 2, "rc=%d %s" % (r.returncode, out(r)[:140]))
        case("exempt-targets-parser", migmod.exempt_targets("WITH x AS (SELECT 1) DELETE FROM [a]; DROP TABLE IF EXISTS main.b; REPLACE INTO c VALUES (1); INSERT OR REPLACE INTO d VALUES (1); UPDATE e SET x=1; SELECT * FROM f; DELETE FROM g WHERE id IN (SELECT 1 FROM h);") == {"a", "b", "c", "d", "g"}, "targets differ")
        db, mdir = seeded(td, {"0004_del.sql": "DELETE FROM stock_moves WHERE id > 2;\n"}); r = migrate(db, mdir)
        case("normal-mode-named-delete-allowed", r.returncode == 0 and count(db, "stock_moves") == 2, "rc=%d %s" % (r.returncode, out(r)[:120]))

    if "refuse" in GROUPS:
        T1 = "CREATE TABLE half (id INTEGER PRIMARY KEY) STRICT;\n"
        for name, text, why in (("commit", T1 + "COMMIT;\n", "COMMIT"), ("begin", "BEGIN;\n" + T1, "BEGIN"), ("savepoint", "SAVEPOINT s;\n" + T1, "SAVEPOINT"),
                                ("pragma-fk", "PRAGMA foreign_keys = OFF;\n" + T1, "foreign_keys"), ("pragma-writable", "PRAGMA writable_schema = ON;\n" + T1, "PRAGMA"),
                                ("pragma-legacy", "PRAGMA legacy_alter_table = ON;\n" + T1, "PRAGMA"), ("pragma-main", "PRAGMA main.user_version = 9;\n" + T1, "PRAGMA"),
                                ("attach", "ATTACH DATABASE '" + td + "/zz_attached.db' AS aux;\n" + T1, "ATTACH"), ("detach", "DETACH DATABASE aux;\n" + T1, "DETACH"),
                                ("vacuum", "VACUUM;\n" + T1, "VACUUM"), ("dot", ".read other.sql\n" + T1, "dot"), ("load-extension", "SELECT load_extension('x');\n" + T1, "load_extension")):
            db, mdir = seeded(td, {"0004_x.sql": text}); before = fingerprint(db)
            r = migrate(db, mdir)
            case("refuse-%s" % name, r.returncode != 0 and why.lower() in out(r).lower(), "rc=%d %s" % (r.returncode, out(r)[:120]))
            case("refuse-%s-db-identical" % name, fingerprint(db) == before and count(db, "schema_migrations") == 3 and not os.path.exists(td + "/zz_attached.db"), "database changed")
        DEL = "DELETE FROM stock_moves;\n"
        for nm, text, why in (("typo-table", "-- migrate: may-delete stock_movez\n" + DEL, "does not exist"), ("unknown-name", "-- migrate: maydelete stock_moves\n" + DEL, "not a known directive"),
                              ("list-form", "-- migrate: may-delete items, stock_moves\n" + DEL, "one table"), ("mid-file", DEL + "-- migrate: may-delete stock_moves\n", "outside the leading"),
                              ("rebuild-not-first", "-- migrate: may-delete stock_moves\n-- migrate: rebuild\n" + DEL, "FIRST line"), ("empty", "-- migrate:\n" + DEL, "not a known directive")):
            db, mdir = seeded(td, {"0004_x.sql": text}); before = fingerprint(db)
            r = migrate(db, mdir)
            case("directive-%s-refused" % nm, r.returncode != 0 and why in out(r) and "-- migrate" in out(r), "rc=%d %s" % (r.returncode, out(r)[:160]))
            case("directive-%s-db-identical" % nm, fingerprint(db) == before and count(db, "stock_moves") == 5, "database changed")
        db, mdir = seeded(td, {"0004_words.sql": "-- COMMIT; BEGIN; PRAGMA foreign_keys=OFF; ATTACH x\n/* ROLLBACK */\nCREATE TABLE words (id INTEGER PRIMARY KEY, note TEXT NOT NULL DEFAULT 'COMMIT; BEGIN; ATTACH') STRICT;\nCREATE TRIGGER words_t AFTER INSERT ON words BEGIN SELECT 1; END;\n"})
        r = migrate(db, mdir)
        case("keywords-in-comments-strings-triggers-accepted", r.returncode == 0, out(r)[:150])

    if "race" in GROUPS:
        if W("race", "two"):
            d, mdir = mkdir(td); db = d + "/race.db"
            h = sqlite3.connect(db, isolation_level=None); h.execute("PRAGMA journal_mode=WAL")
            h.execute("CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, name TEXT NOT NULL, checksum TEXT NOT NULL, applied_at INTEGER NOT NULL) STRICT")
            h.execute("BEGIN IMMEDIATE")           # we hold the write lock: both migrators read the (empty) ledger, then queue behind us
            # Each migrator runs under sqlite-migrate-runner.py, which creates its ready file when the migrator starts BEGIN (after its ledger
            # peek, right before the write-lock wait); the shipped migrate.py has no test hook. We commit only once both files exist. No /proc, no settle sleep: readiness is signalled, not guessed.
            readies = [d + "/ready%d" % k for k in range(2)]
            ps = [subprocess.Popen(traced(rf, db, mdir), stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) for rf in readies]
            miss = wait_ready(readies, ps)
            case("two-migrators-signal-ready", not miss, miss)
            if miss:
                for p in ps: p.kill()
            h.execute("COMMIT")
            outs = [p.communicate() for p in ps]
            applied = sum(o[0].count("applied ") for o in outs)
            case("two-migrators-both-exit-0", all(p.returncode == 0 for p in ps), str([o[1][-120:] for o in outs]))
            case("two-migrators-apply-each-once", applied == 3 and count(db, "schema_migrations") == 3, "applied lines=%d" % applied)

        if W("race", "hook"):
            # The shipped migrator carries no test hook: no READY/MIGRATE_TEST name, and no environment lookup at all (its only inputs are argv).
            src = open(M + "/bootstrap/migrate.py", encoding="utf-8").read()
            envs = re.findall(r"os\.environ|os\.getenv|os\.putenv|environ\b", src)
            case("shipped-migrate-has-no-test-hook", "MIGRATE_TEST" not in src and "READY" not in src and not envs, "env lookups=%s" % envs)
            # the runner must see a BEGIN that sits behind SQL comments and whitespace (sqlite reports the statement text as written)
            d, mdir = mkdir(td); probe = d + "/begin-probe.py"; seen_ok = []
            for k_ in range(3):
                rfk = d + "/ready-c%d" % k_; open(probe, "w").write("import sqlite3, sys\nc = sqlite3.connect(sys.argv[1], isolation_level=None)\nc.execute(%r); c.execute('SELECT 1'); c.execute('COMMIT')\n" % ('/* c */ BEGIN IMMEDIATE', '-- c\nBEGIN', '  \n/* a */ -- b\n BEGIN')[k_])
                subprocess.run([sys.executable, "-I", "-B", RUNNER, rfk, probe, d + "/c.db"], capture_output=True, text=True)
                seen_ok.append(os.path.exists(rfk) and os.path.exists(rfk + ".locked"))
            case("runner-sees-begin-behind-comments", all(seen_ok), str(seen_ok))
            d, mdir = mkdir(td); db = d + "/sig.db"; rf = d + "/ready-sig"
            r = subprocess.run(traced(rf, db, mdir), capture_output=True, text=True)
            case("runner-signals-ready-and-locked", r.returncode == 0 and os.path.exists(rf) and os.path.exists(rf + ".locked"), "rc=%d ready=%s locked=%s %s" % (r.returncode, os.path.exists(rf), os.path.exists(rf + ".locked"), r.stderr[-100:]))

        if W("race", "hook"):
            # A migrator must BLOCK on the write lock, not slip past it (BEGIN IMMEDIATE, not a deferred BEGIN): while we hold the lock its
            # `.locked` marker (written by the runner when the statement after BEGIN starts, i.e. once BEGIN returned) must never appear; one-sided, so a correct runner is never red.
            d, mdir = mkdir(td); db = d + "/lk.db"; rf = d + "/ready-lk"
            h = sqlite3.connect(db, isolation_level=None); h.execute("PRAGMA journal_mode=WAL")
            h.execute("CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, name TEXT NOT NULL, checksum TEXT NOT NULL, applied_at INTEGER NOT NULL) STRICT")
            h.execute("BEGIN IMMEDIATE")
            p = subprocess.Popen(traced(rf, db, mdir), stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            miss = wait_ready([rf], [p]); early = False
            if not miss:
                t_end = time.time() + 1.5
                while time.time() < t_end and p.poll() is None:
                    if os.path.exists(rf + ".locked"): early = True; break
                    time.sleep(0.005)
            else: p.kill()
            h.execute("COMMIT"); o, e = p.communicate()
            case("migrator-blocks-on-the-write-lock-until-released", not miss and not early and p.returncode == 0 and os.path.exists(rf + ".locked"), "miss=%r early=%s rc=%s %s" % (miss, early, p.returncode, e[-100:]))

        if W("race", "retry"):
            calls = [0]
            def flaky():
                calls[0] += 1
                if calls[0] < 4: raise sqlite3.OperationalError("database is locked")
                return "done"
            try: res = migmod.retry(flaky, "t", 5.0)
            except BaseException as e: res = repr(e)
            case("retry-recovers-after-busy", res == "done" and calls[0] == 4, "calls=%d result=%s" % (calls[0], res))
            def always(): raise sqlite3.OperationalError("database table is locked")
            try: migmod.retry(always, "t", 0.1); msg = ""
            except SystemExit as e: msg = str(e.code)
            except BaseException as e: msg = "unclean: " + repr(e)
            case("retry-gives-up-with-a-clean-message", msg.startswith("migrate:") and "stayed locked" in msg, msg[:100])
            def other(): raise sqlite3.OperationalError("no such table: x")
            try: migmod.retry(other, "t", 5.0); got = ""
            except sqlite3.OperationalError as e: got = str(e)
            except BaseException as e: got = "unclean: " + repr(e)
            case("retry-does-not-swallow-other-errors", got == "no such table: x", got)
        if W("race", "park"):
            # Deterministic witness of "the decision is re-made under the lock": A peeks the EMPTY ledger and is parked (runner park point, before
            # BEGIN IMMEDIATE); B runs a full migration; A is released and must find the ledger full, apply nothing, exit 0. No scheduling luck involved.
            d, mdir = mkdir(td); db = d + "/park.db"; rfa, rfb, gate = d + "/ready-a", d + "/ready-b", d + "/release"
            pa = subprocess.Popen(traced(rfa, db, mdir), stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=dict(os.environ, RUNNER_PARK_UNTIL=gate))
            miss = wait_ready([rfa], [pa])
            if miss: pa.kill()
            rb = subprocess.run(traced(rfb, db, mdir), capture_output=True, text=True)
            held = not miss and pa.poll() is None and not os.path.exists(rfa + ".locked")   # A is still parked: it took no lock while B ran
            after_b = fingerprint(db) if os.path.exists(db) else ""
            open(gate, "w").close()
            oa, ea = pa.communicate()
            case("park-b-migrates-fully-while-a-is-parked", not miss and held and rb.returncode == 0 and rb.stdout.count("applied ") == 3 and count(db, "schema_migrations") == 3,
                 "miss=%r held=%s rb=%s %s" % (miss, held, rb.returncode, rb.stderr[-100:]))
            vers = []
            if rb.returncode == 0:              # B died => no ledger to read: leave vers empty so the case FAILS with its own message
                vc = sqlite3.connect(db)
                try: vers = [v for (v,) in vc.execute("SELECT version FROM schema_migrations ORDER BY version")]
                finally: vc.close()
            case("park-late-migrator-exit-0-applies-nothing", pa.returncode == 0 and "applied " not in oa and vers == [1, 2, 3] and fingerprint(db) == after_b,
                 "rc=%s applied=%r versions=%s unchanged=%s %s" % (pa.returncode, oa[:60], vers, fingerprint(db) == after_b, ea[-150:]))
        # SMOKE ONLY: no mutation proves these two cases can fail (whether eight migrators overlap is up to the scheduler). The witness for the
        # unlocked-peek mutation (the locked re-read of the ledger) is race:park above, which builds the interleaving.
        if W("race", "eight"):
            allok, once, tb = True, True, ""
            for rnd in range(5):                    # fresh database each round: the open + WAL switch + first BEGIN race
                d, mdir = mkdir(td); db = d + "/f.db"
                flag = d + "/go"      # barrier: every interpreter signals ready (its own file) and spins on the flag; we release only when all 8 have
                readies = [d + "/ready%d" % k for k in range(8)]
                ps = [subprocess.Popen([sys.executable, "-I", "-B", "-c", BARRIER, flag, rf, M + "/bootstrap/migrate.py", db, "--dir", mdir, "--pragmas", M + "/pragmas.sql"],
                                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) for rf in readies]
                miss = wait_ready(readies, ps)
                if miss:
                    for p in ps: p.kill()
                    allok = False; tb = tb or "eight-migrators barrier: " + miss
                    open(flag, "w").close()
                    for p in ps: p.communicate()
                    continue
                open(flag, "w").close()
                outs = [p.communicate() for p in ps]
                if not all(p.returncode == 0 for p in ps): allok = False; tb = tb or " | ".join(o[1][-100:] for o in outs if o[1])
                if sum(o[0].count("applied ") for o in outs) != 3 or count(db, "schema_migrations") != 3: once = False
            case("eight-migrators-fresh-db-all-exit-0", allok and "Traceback" not in tb, tb[:200])
            case("eight-migrators-fresh-db-apply-each-once", once, "a file was applied twice or never")

    if "collector" in GROUPS:
        missing = td + "/nowhere/none.db"; os.makedirs(td + "/nowhere")
        r = run([M + "/observability/collect.py", missing])
        case("collector-missing-db-up-0", r.returncode == 0 and "\nsqlite_up 0" in "\n" + r.stdout, "rc=%d %s" % (r.returncode, r.stdout[:80]))
        case("collector-missing-db-creates-nothing", os.listdir(td + "/nowhere") == [], str(os.listdir(td + "/nowhere")))
        good = td + "/good.db"; assert migrate(good, M + "/migrations").returncode == 0
        r = run([M + "/observability/collect.py", good])
        case("collector-existing-db-up-1", "\nsqlite_up 1" in "\n" + r.stdout and "sqlite_collect_timestamp_seconds" in r.stdout, r.stdout[:100] + r.stderr[:100])

    if "seed" in GROUPS:
        def gate(extra_mig, extra_files=None, query=None, expect=None):
            d = tempfile.mkdtemp(dir=td); mm = d + "/sqlite"; shutil.copytree(M, mm, ignore=shutil.ignore_patterns("__pycache__"))
            open(mm + "/migrations/0004_hard.sql", "w").write(extra_mig)
            for f in glob_queries(mm): os.remove(f)
            open(mm + "/queries/hard.sql", "w").write(query); open(mm + "/queries/hard.expect", "w").write(expect)
            for rel, text in (extra_files or {}).items():
                os.makedirs(os.path.dirname(mm + "/" + rel), exist_ok=True); open(mm + "/" + rel, "w").write(text)
            return run([mm + "/gates/explain-check.py", "--module-dir", mm])
        def glob_queries(mm): return [mm + "/queries/" + f for f in os.listdir(mm + "/queries")]
        HARD = """CREATE TABLE nodes (
  tenant INTEGER NOT NULL, code TEXT NOT NULL, parent_code TEXT, kind TEXT NOT NULL CHECK (kind IN ('a','b','c')),
  weight INTEGER NOT NULL CHECK (weight BETWEEN 1 AND 10), label_len INTEGER GENERATED ALWAYS AS (length(code)) VIRTUAL,
  PRIMARY KEY (tenant, code),
  FOREIGN KEY (tenant, parent_code) REFERENCES nodes (tenant, code) ON DELETE SET NULL
) STRICT, WITHOUT ROWID;
CREATE UNIQUE INDEX nodes_kind_uq ON nodes (kind, weight) WHERE parent_code IS NULL;
CREATE INDEX nodes_parent ON nodes (tenant, parent_code);
"""
        if W("seed", "hard"):
            r = gate(HARD, query="SELECT code FROM nodes WHERE tenant = :t AND parent_code = :p;\n", expect="table: nodes\nuses: nodes_parent\n")
            case("seed-hard-schema-seeded", r.returncode == 0 and "unseeded" not in r.stdout, (r.stdout + r.stderr)[:200])

        if W("seed", "unseedable"):
            IMPOSSIBLE = "CREATE TABLE gate_t (id INTEGER PRIMARY KEY, code TEXT NOT NULL CHECK (code = 'only-this-exact-text'), n INTEGER NOT NULL) STRICT;\nCREATE INDEX gate_t_n ON gate_t (n);\n"
            q = "SELECT id FROM gate_t WHERE n = :n;\n"; e = "table: gate_t\nuses: gate_t_n\n"
            r = gate(IMPOSSIBLE, query=q, expect=e)
            case("seed-unseedable-table-in-a-query-fails-with-hint", r.returncode != 0 and "gates/seed/gate_t.sql" in r.stdout and "FAIL EXPLAIN" in r.stdout, (r.stdout + r.stderr)[:200])
            seed_sql = "WITH RECURSIVE s(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM s WHERE i < 300) INSERT INTO gate_t (code, n) SELECT 'only-this-exact-text', i FROM s;\n"
            r = gate(IMPOSSIBLE, {"gates/seed/gate_t.sql": seed_sql}, query=q, expect=e)
            case("seed-file-supplies-the-rows", r.returncode == 0 and "unseeded" not in r.stdout, (r.stdout + r.stderr)[:200])

        if W("seed", "plan"):
            # every table in a plan must be listed or scan-ok
            JOIN = "SELECT i.sku, m.delta FROM items i JOIN stock_moves m ON m.item_id = i.id WHERE i.sku = :sku;\n"
            r = gate("SELECT 1;\n".replace("SELECT 1;\n", "CREATE TABLE unused_z (id INTEGER PRIMARY KEY) STRICT;\n"), query=JOIN, expect="table: items\nuses: items_sku_uq\n")
            case("plan-table-not-listed-fails", r.returncode != 0 and "stock_moves" in r.stdout, (r.stdout + r.stderr)[:200])
            r = gate("CREATE TABLE unused_z (id INTEGER PRIMARY KEY) STRICT;\n", query=JOIN, expect="table: items, stock_moves\nuses: items_sku_uq, stock_moves_item_moved\n")
            case("plan-all-tables-listed-passes", r.returncode == 0, (r.stdout + r.stderr)[:200])
            # `uses:` must be an index the PLAN names: an alias that spells an index name proves nothing (the old gate matched any word of the plan)
            r = gate("CREATE INDEX ix ON stock_moves (delta);\n", query="SELECT ix.id FROM items AS ix WHERE ix.sku = :sku;\n", expect="table: items\nuses: ix\n")
            case("plan-uses-must-be-an-index-the-plan-names", r.returncode != 0 and "does not use index ix" in r.stdout, (r.stdout + r.stderr)[:200])
            # a SEARCH over an AUTOMATIC index builds a throwaway index = a scan of the table on every execution
            r = gate("CREATE TABLE unused_z (id INTEGER PRIMARY KEY) STRICT;\n", query="SELECT i.id FROM items i JOIN stock_moves m ON m.reason = i.currency WHERE i.sku >= :sku;\n",
                     expect="table: items, stock_moves\nuses: items_sku_uq\n")
            case("plan-automatic-index-counts-as-a-scan", r.returncode != 0 and "automatic index" in r.stdout and "stock_moves" in r.stdout, (r.stdout + r.stderr)[:260])
            r = gate("CREATE TABLE unused_z (id INTEGER PRIMARY KEY) STRICT;\n", query="SELECT i.id FROM items i JOIN stock_moves m ON m.reason = i.currency WHERE i.sku >= :sku;\n",
                     expect="table: items\nuses: items_sku_uq\nscan-ok: stock_moves - a waived scan stays waived\n")
            case("plan-automatic-index-waived-by-scan-ok", r.returncode == 0, (r.stdout + r.stderr)[:200])

        if W("seed", "scanok"):
            SCANJ = "SELECT i.sku, m.delta FROM items i JOIN stock_moves m ON m.moved_at = i.created_at WHERE i.sku = :sku;\n"
            r = gate("CREATE TABLE unused_z (id INTEGER PRIMARY KEY) STRICT;\n", query=SCANJ, expect="table: items\nuses: items_sku_uq\nscan-ok: stock_moves\n")
            case("scan-ok-without-reason-fails", r.returncode != 0 and "reason" in r.stdout, (r.stdout + r.stderr)[:200])
            r = gate("CREATE TABLE unused_z (id INTEGER PRIMARY KEY) STRICT;\n", query=SCANJ, expect="table: items\nuses: items_sku_uq\nscan-ok: stock_moves - tiny reference table in this demo\n")
            case("scan-ok-with-reason-passes", r.returncode == 0, (r.stdout + r.stderr)[:200])

if "policy" in GROUPS:
    # The detector-level rows of the migration policy (sqlite-policy-driver.py), then the permanent mutations of the policy (sqlite-policy-mutants.py).
    # MUTATION HARNESS RULES: (1) the unmutated control, placed exactly where the mutants are placed, must give every row OK, else the harness is broken
    # and no row is judged; (2) each mutation asserts its anchor occurs exactly once and that the edit changed the file; (3) a mutant must still run to
    # a normal verdict (exit 0, every row of its family printed, no CRASH in the kill row): anything else is a harness FAILURE naming the mutant, never
    # a kill; (4) the kill is the SPECIFIC row turning DIFF; (5) a no-op edit that applies must be reported SURVIVED.
    import concurrent.futures
    DRIVER = MOD + "/scripts/tests/sqlite-policy-driver.py"
    mut = load(MOD + "/scripts/tests/sqlite-policy-mutants.py", "policy_mutants")
    with tempfile.TemporaryDirectory() as ptd:
        def mktree(name):
            keep = ("bootstrap", "migrations", "pragmas.sql")           # all the driver reads: a small tmpfs must hold ~80 copies
            tree = os.path.join(ptd, name); shutil.copytree(M, tree + "/sqlite", ignore=lambda d, names: [n for n in names if n == "__pycache__" or (d == M and n not in keep)]); return tree
        def drive(tree, family="", kill=""):
            try: r = subprocess.run([sys.executable, "-I", "-B", DRIVER, tree] + ([family, kill] if family else []), capture_output=True, text=True, timeout=900)
            except subprocess.TimeoutExpired: return -1, {}, "the driver did not finish in 900 s (a starved machine: the verdict is the harness's, not the policy's)"
            rows = dict(l.split("\t", 1) for l in r.stdout.splitlines() if "\t" in l)
            return r.returncode, rows, (r.stderr or "")[-200:]
        def judge(mid, rel, old, new, kill, nofam=False):
            """-> (verdict, why): killed | survived | harness (the harness, not the code under test, is at fault)."""
            try: return judge_in(mid, rel, old, new, kill, nofam)
            except OSError as e: return "harness", "scratch space or file error (%s): the mutation harness needs about 100 MB of temp space" % e
        def judge_in(mid, rel, old, new, kill, nofam=False):
            tree = mktree("m-" + mid); path = os.path.join(tree, rel); s = open(path, encoding="utf-8").read(); s2 = s
            for o, n in (zip(old, new) if isinstance(old, tuple) else [(old, new)]):
                if s2.count(o) != 1: return "harness", "anchor occurs %d times in %s (must be exactly once): %s" % (s2.count(o), rel, o[:60])
                s2 = s2.replace(o, n)
            if s2 == s and new != old: return "harness", "the edit did not change %s" % rel
            open(path, "w", encoding="utf-8").write(s2)
            rc, rows, err = drive(tree, kill.split("-")[0], kill); shutil.rmtree(tree, ignore_errors=True)
            if rc != 0 or kill not in rows: return "harness", "the mutant did not run to a verdict (rc %d): %s" % (rc, err)
            if rows[kill].startswith("DIFF CRASH") : return "harness", "the kill row crashed instead of giving a verdict: %s" % rows[kill][:100]
            return ("survived" if rows[kill] == "OK" else "killed"), rows[kill][:100]
        ctl = mktree("control"); rc, base, err = drive(ctl)
        broken = rc != 0 or not base or any(v != "OK" for v in base.values())
        case("policy-harness-control-every-row-ok", not broken, "the mutation harness is broken: the unmutated copy gives rc=%d %s %s" % (rc, [k for k, v in base.items() if v != "OK"][:4], err))
        for k in sorted(base): case("policy-row-" + k, base[k] == "OK", base[k])
        if not broken:
            # BEHAVIOUR_ONLY (perf, set only by the selftest's bmut): judge just the mutants whose case name starts with it, so a selftest mutation of ONE policy
            # row or mutant does not re-run all ~80 policy mutants it does not look at. Unset (the full suite, a user's run), every mutant is judged.
            only = os.environ.get("BEHAVIOUR_ONLY", "")
            mname = lambda m: "policy-mutant-%s-kills-%s" % (m[0], m[4])
            with concurrent.futures.ThreadPoolExecutor(max_workers=6) as ex:
                results = list(ex.map(lambda m: (m, judge(*m)), [m for m in mut.MUTANTS if mname(m).startswith(only)]))
            for m, (v, why) in results: case(mname(m), v == "killed", "%s: %s" % (v.upper(), why))
            if "policy-harness-selfcheck-noop-edit-is-reported-survived".startswith(only) or only.startswith("policy-harness-selfcheck-noop-edit-is-reported-survived"):
                v, why = judge(*mut.NOOP)
                case("policy-harness-selfcheck-noop-edit-is-reported-survived", v == "survived", "a no-op edit was judged %s (%s)" % (v, why))
print("behaviour: %d ok, %d failed" % (ok, bad)); sys.exit(1 if bad else 0)
