#!/usr/bin/env python3
"""live_test.py - the outbox's properties against a REAL PostgreSQL (started by scripts/db-outbox-live.sh).

  live_test.py --container C --workdir W [--relay PATH] [--only a,b] [--setup] [--list]

Every case prints `PASS name` or `FAIL name: why`; the last line is `live: P passed, F failed (expected E)` and the exit
status is 1 unless F == 0 and P == E (a run that executed fewer cases than selected is a failure, never a pass).
The cases that matter attack the guarantee with the INTERLEAVING that would break it, not a happy path:

  same_transaction_*          the business row and the outbox row commit or vanish together (rollback, a failing outbox
                              insert, a writer killed between the two statements)
  crash_after_publish_*       the relay is SIGKILLed after the sink holds the message and before the mark: the message
                              is delivered AGAIN (same dedup_key), never lost
  two_relays_*                a second relay runs while the first holds its row locks: it neither waits nor takes
                              the same rows; nothing is delivered twice, nothing is left behind
  commit_order_*              a transaction that inserted an EARLIER id commits AFTER a later id: the relay publishes
                              nothing newer until it ends, then (txid, id) order; id order is NOT promised (shown)
  per_key_order_*             the earlier seq of a key sits in the later transaction: still published first
  cleanup_*                   expired published rows go; unpublished rows (old, poison, backing off) never do
  poison_*                    a sink that always refuses one key: others flow, the row is surfaced by metric/state
  roles_*                     every denied statement of every role, and the exact grant set
  runner_*                    the migration runner: idempotent, refuses an edited applied file, a failing
                              migration leaves nothing, two migrators never run at once, the ledger cannot be forged

The mutants run a case against a patched copy of relay.py (--relay): scripts/db-outbox-live.sh --mutants.
"""
import argparse
import json
import os
import shutil
import signal
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "..", "py"))
import pgsession  # noqa: E402
from pgsession import PsqlError, Session  # noqa: E402

A = argparse.ArgumentParser()
A.add_argument("--container")
A.add_argument("--workdir")
A.add_argument("--relay", default=os.path.join(HERE, "relay.py"))
A.add_argument("--only", default="")
A.add_argument("--setup", action="store_true")
A.add_argument("--list", action="store_true")
A.add_argument("--repeat", type=int, default=1)
A.add_argument("--apply-sql", default="")
A.add_argument("--migrate", default="")
A.add_argument("--setup-upto", type=int, default=0, help="--setup applies only the migrations numbered up to this (a database at an earlier release)")
ARGS = A.parse_args()

MIG_DIR = os.path.join(HERE, "..", "migrations")
MIGRATE = ARGS.migrate or os.path.join(HERE, "..", "..", "py", "migrate.py")
SINK = r'''
import json, os, sys, time
class Sink:
    """test sink: appends the message (fsync) to SINK_EVENTS; SINK_GATE: after the append, signal and wait for `go`
    (first message only); SINK_REFUSE_PREFIX: refuse keys with that prefix; SINK_SLEEP: seconds per message."""
    def publish(self, msg):
        pre = os.environ.get("SINK_REFUSE_PREFIX")
        if pre and msg["key"].startswith(pre):
            raise RuntimeError("sink refuses " + msg["key"])
        if os.environ.get("SINK_SLEEP"):
            time.sleep(float(os.environ["SINK_SLEEP"]))
        rec = dict(msg, owner=os.environ.get("SINK_OWNER", ""))
        with open(os.environ["SINK_EVENTS"], "ab", buffering=0) as f:
            f.write((json.dumps(rec, sort_keys=True) + "\n").encode()); os.fsync(f.fileno())
        g = os.environ.get("SINK_GATE")
        if g and not os.path.exists(g + "/gated"):
            open(g + "/gated", "w").close(); open(g + "/ready", "w").close()
            end = time.time() + 60
            while not os.path.exists(g + "/go"):
                if time.time() > end: raise RuntimeError("gate never opened")
                time.sleep(0.02)
'''


# A password file in a private tmp dir, never the password in the environment or on argv (both are readable by other processes).
# PGPASS_FROM_SECRET builds the 0600 file from /run/secrets/<name>; the trap removes it (so psql is not exec'd).
PGPASS_SETUP = ('umask 077; PGPASSFILE=$(mktemp); export PGPASSFILE; trap \'rm -f "$PGPASSFILE"\' EXIT; ')
PGPASS_ESC = "sed 's/[\\\\:]/\\\\&/g'"


def pgpass_from_secret(secret):
    return PGPASS_SETUP + '{ printf \'*:*:*:*:\'; %s /run/secrets/%s; } > "$PGPASSFILE"; ' % (PGPASS_ESC, secret)


def sh_argv(user, secret, app, host="127.0.0.1"):
    ssl = "require" if host == "127.0.0.1" else "disable"
    return ["docker", "exec", "-i", ARGS.container, "sh", "-c",
            pgpass_from_secret(secret) + 'PGAPPNAME=%s PGSSLMODE=%s PGCONNECT_TIMEOUT=5 psql -X -q -At -h %s -U %s -d app 2>&1' % (app, ssl, host, user)]


ROLES = {"app_rw": "db_app_password", "app_migrator": "db_migrator_password", "app_ro": "db_readonly_password",
         "app_monitor": "db_monitor_password", "app_backup": "db_backup_password", "app_outbox_relay": "db_outbox_relay_password",
         "postgres": "db_superuser_password"}


def sess(role, app="t"):
    return Session(sh_argv(role, ROLES[role], app, "/var/run/postgresql" if role == "postgres" else "127.0.0.1"), timeout=30)


def q(role, sql, app="q"):
    s = sess(role, app)
    try:
        return s.query(sql)
    finally:
        s.close()


def su(sql):
    return q("postgres", sql, "su")


def val(sql):
    r = [x for x in su(sql) if x != ""]
    return r[0] if r else ""


def reset():
    su("TRUNCATE outbox.outbox;")
    for f in os.listdir(WORK):
        p = os.path.join(WORK, f)
        if os.path.isfile(p) and f != "sinkplug.py":
            os.unlink(p)
        elif os.path.isdir(p):
            shutil.rmtree(p)


def wait_for(path, secs=30):
    end = time.time() + secs
    while not os.path.exists(path):
        if time.time() > end:
            raise AssertionError("timeout waiting for " + path)
        time.sleep(0.02)


def terminate(app):
    """connection death of every backend with this application_name, then wait until none is left."""
    su("SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE application_name = '%s';" % app)
    end = time.time() + 15
    while val("SELECT count(*) FROM pg_stat_activity WHERE application_name = '%s'" % app) != "0":
        if time.time() > end:
            raise AssertionError("backend %s did not go away" % app)
        time.sleep(0.05)


def relay_cmd(app, extra=(), sink="plugin:%s:Sink" % "__SINK__", retention="3600"):
    return ["python3", "-I", "-B", ARGS.relay, "--psql-argv-json", json.dumps(sh_argv("app_outbox_relay", ROLES["app_outbox_relay"], app)),
            "--sink", sink.replace("__SINK__", os.path.join(WORK, "sinkplug.py")), "--retention-seconds", retention, *extra]


def relay_env(owner="", **kw):
    e = dict(os.environ, SINK_EVENTS=os.path.join(WORK, "events.jsonl"), SINK_OWNER=owner)
    e.update({k: str(v) for k, v in kw.items()})
    return e


def run_relay(app, extra=("--once",), timeout=60, **env):
    p = subprocess.run(relay_cmd(app, extra), env=relay_env(app, **env), capture_output=True, text=True, timeout=timeout)
    return p.returncode, p.stdout + p.stderr


def events():
    p = os.path.join(WORK, "events.jsonl")
    if not os.path.exists(p):
        return []
    return [json.loads(x) for x in open(p).read().splitlines() if x]


INS = "INSERT INTO outbox.outbox (key, seq, topic, event_type, payload) VALUES (%s, %d, 'orders', 'order.created', '{\"n\": %d}');"


def ins(key, seq, n=0):
    return INS % (pgsession.lit(key), seq, n)


def expect_error(s, sql, needle):
    try:
        s.query(sql)
    except PsqlError as e:
        assert needle in str(e), "expected %r in the error, got %r" % (needle, str(e))
        try:
            s.query("ROLLBACK;")
        except PsqlError:
            pass
        return
    raise AssertionError("the statement succeeded but must be refused (%s): %s" % (needle, sql[:90]))


CASES = []


def case(f):
    CASES.append(f)
    return f


# ---- same transaction ---------------------------------------------------------------------------------------
@case
def same_transaction_commit_and_rollback_move_both_rows_together():
    reset()
    su("DELETE FROM app.live_orders;")
    w = sess("app_rw", "w1")
    w.query("BEGIN; INSERT INTO app.live_orders VALUES (1, 'new'); " + ins("order:1", 1) + " ROLLBACK;")
    assert val("SELECT count(*) FROM app.live_orders") == "0" and val("SELECT count(*) FROM outbox.outbox") == "0", "rollback left a row behind"
    w.query("BEGIN; INSERT INTO app.live_orders VALUES (2, 'new'); " + ins("order:2", 1) + " COMMIT;")
    assert val("SELECT count(*) FROM app.live_orders") == "1" and val("SELECT count(*) FROM outbox.outbox") == "1", "commit did not land both"
    # the outbox insert fails (a seq reused for the key): the business row of the SAME transaction must not survive
    try:
        w.query("BEGIN; INSERT INTO app.live_orders VALUES (3, 'new'); " + ins("order:2", 1) + " COMMIT;")
    except PsqlError:
        pass
    try:
        w.query("ROLLBACK;")
    except PsqlError:
        pass
    assert val("SELECT count(*) FROM app.live_orders WHERE id = 3") == "0", "the business row survived a failed outbox insert"
    w.close()


@case
def same_transaction_a_writer_killed_between_the_two_statements_leaves_neither():
    reset()
    su("DELETE FROM app.live_orders;")
    w = sess("app_rw", "wkill")
    w.query("BEGIN; INSERT INTO app.live_orders VALUES (10, 'new');")
    w.query(ins("order:10", 1))             # both statements ran; the COMMIT never will
    w.kill()
    terminate("wkill")
    assert val("SELECT count(*) FROM app.live_orders WHERE id = 10") == "0" and val("SELECT count(*) FROM outbox.outbox") == "0"
    w.close()


# ---- crash between publish and mark ---------------------------------------------------------------------------
@case
def crash_after_publish_before_mark_delivers_again_and_never_loses():
    reset()
    w = sess("app_rw", "w")
    w.query("BEGIN;" + ins("a", 1) + ins("b", 1) + ins("c", 1) + "COMMIT;")
    w.close()
    gate = os.path.join(WORK, "gate")
    os.mkdir(gate)
    p = subprocess.Popen(relay_cmd("relayA", ["--once", "--batch", "10"]), env=relay_env("relayA", SINK_GATE=gate), stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    try:
        wait_for(gate + "/ready")           # the sink has the first message on disk; the relay has not marked anything
        assert len(events()) == 1
        p.send_signal(signal.SIGKILL)
        p.wait(timeout=10)
    finally:
        if p.poll() is None:
            p.kill()
    terminate("relayA")
    assert val("SELECT count(*) FROM outbox.outbox WHERE published_at IS NULL") == "3", "a row was marked although the relay died before the mark"
    first = events()[0]
    rc, out = run_relay("relayB", ("--once", "--batch", "10"))
    assert rc == 0, out
    ev = events()
    assert val("SELECT count(*) FROM outbox.outbox WHERE published_at IS NULL") == "0", "rows are still unpublished after the restart"
    keys = sorted(e["key"] for e in ev)
    assert keys == ["a", "b", "c"] or sorted(set(keys)) == ["a", "b", "c"], "a row was lost: %s" % keys
    dup = [e for e in ev if e["key"] == first["key"]]
    assert len(dup) == 2 and dup[0]["dedup_key"] == dup[1]["dedup_key"], "the killed batch must be delivered again with the SAME dedup_key: %s" % dup


# ---- two relays -----------------------------------------------------------------------------------------------
@case
def two_relays_second_one_skips_locked_rows_and_nothing_is_delivered_twice():
    reset()
    w = sess("app_rw", "w")
    w.query("BEGIN;" + "".join(ins("k%02d" % i, 1, i) for i in range(20)) + "COMMIT;")
    w.close()
    gate = os.path.join(WORK, "gate")
    os.mkdir(gate)
    a = subprocess.Popen(relay_cmd("relay1", ["--once", "--batch", "5"]), env=relay_env("relay1", SINK_GATE=gate), stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    try:
        wait_for(gate + "/ready")           # relay1 holds the locks of its 5 rows and is parked inside the sink
        t0 = time.time()
        rc, out = run_relay("relay2", ("--once", "--batch", "5"), timeout=40)
        took = time.time() - t0
        assert rc == 0, "the second relay failed while the first held locks (it must skip them, not wait): " + out
        got2 = [e for e in events() if e["owner"] == "relay2"]
        assert len(got2) == 15, "relay2 should deliver the 15 rows relay1 does not hold, got %d (took %.1fs)" % (len(got2), took)
        open(gate + "/go", "w").close()
        a.wait(timeout=40)
        assert a.returncode == 0, a.stdout.read().decode()
    finally:
        if a.poll() is None:
            a.kill()
    ev = events()
    ids = [e["id"] for e in ev]
    assert len(ids) == 20 and len(set(ids)) == 20, "every row exactly once: %d deliveries, %d distinct" % (len(ids), len(set(ids)))
    assert val("SELECT count(*) FROM outbox.outbox WHERE published_at IS NULL") == "0"


# ---- commit order --------------------------------------------------------------------------------------------
def metrics_of(path):
    m = {}
    for ln in open(path).read().splitlines():
        if ln and not ln.startswith("#"):
            k, v = ln.split()
            m[k] = float(v)
    return m


@case
def commit_order_an_earlier_id_committing_late_is_not_overtaken():
    reset()
    w1, w2 = sess("app_rw", "w1"), sess("app_rw", "w2")
    w1.query("BEGIN;" + ins("x", 1))        # id 1, its transaction stays open
    w2.query("BEGIN;" + ins("y", 1) + "COMMIT;")      # id 2 commits first
    prom = os.path.join(WORK, "m.prom")
    rc, out = run_relay("rc1", ("--once", "--metrics-file", prom))
    assert rc == 0, out
    assert events() == [], "the relay published a row newer than a still-open transaction: %s" % [e["key"] for e in events()]
    m = metrics_of(prom)
    assert m["outbox_backlog_rows"] == 1 and m["outbox_oldest_unpublished_age_seconds"] > 0, "the held-back row must show as lag: %s" % m
    w1.query("COMMIT;")
    rc, out = run_relay("rc2", ("--once",))
    assert rc == 0, out
    assert [e["key"] for e in events()] == ["x", "y"], "the late-committing earlier row must go first: %s" % [e["key"] for e in events()]
    w1.close()
    w2.close()


@case
def commit_order_overall_order_is_txid_then_id_not_id():
    reset()
    w1, w2 = sess("app_rw", "w1"), sess("app_rw", "w2")
    w2.query("BEGIN; SELECT pg_current_xact_id();")      # w2's transaction id is taken FIRST (lower)
    w1.query("BEGIN;" + ins("x", 1))                     # but w1 inserts first: id 1, higher txid, open
    w2.query(ins("y", 1) + "COMMIT;")                    # id 2, lower txid, committed
    rc, out = run_relay("rc1", ("--once",))
    assert rc == 0, out
    assert [e["key"] for e in events()] == ["y"], "y (older transaction, higher id) is publishable, x is not yet: %s" % [e["key"] for e in events()]
    w1.query("COMMIT;")
    rc, out = run_relay("rc2", ("--once",))
    assert rc == 0, out
    ev = events()
    assert [e["key"] for e in ev] == ["y", "x"] and ev[0]["id"] > ev[1]["id"], "the promise is (txid, id) order, which here is NOT id order: %s" % [(e["key"], e["id"], e["txid"]) for e in ev]
    assert int(ev[0]["txid"]) < int(ev[1]["txid"]), "eligibility: x's transaction was still open, so it was not eligible before y"
    w1.close()
    w2.close()


@case
def publish_order_is_not_monotone_in_txid_head_of_line():
    reset()
    ws = [sess("app_rw", "wm%d" % i) for i in range(3)]
    ws[0].query("BEGIN;" + ins("K", 1) + "COMMIT;")          # lowest txid
    ws[1].query("BEGIN;" + ins("K", 2) + "COMMIT;")          # K/2: held back until K/1 is published
    ws[2].query("BEGIN;" + ins("J", 1) + "COMMIT;")          # highest txid, another key
    rc, out = run_relay("rm", ("--once", "--batch", "100"))
    assert rc == 0, out
    ev = events()
    tx = [int(e["txid"]) for e in ev]
    assert [(e["key"], e["seq"]) for e in ev] == [("K", 1), ("J", 1), ("K", 2)], [(e["key"], e["seq"]) for e in ev]
    assert tx[0] < tx[1] and tx[1] > tx[2] and tx != sorted(tx), "the publish order is NOT monotone in txid: " + str(tx)
    for w in ws:
        w.close()


@case
def two_writers_racing_on_one_key_commit_in_seq_order_or_the_loser_is_refused():
    import threading
    reset()
    a, b = sess("app_rw", "wa1"), sess("app_rw", "wb1")
    a.query("BEGIN;" + ins("race", 6))                      # A holds the key with seq 6, uncommitted
    res = {}

    def late():
        try:
            b.query("BEGIN;" + ins("race", 5) + "COMMIT;")   # B arrives with a LOWER seq: it waits for A, then is refused
            res["b"] = "committed"
        except PsqlError as e:
            res["b"] = str(e)
    t = threading.Thread(target=late)
    t.start()
    end = time.time() + 20
    while val("SELECT count(*) FROM pg_stat_activity WHERE application_name = 'wb1' AND wait_event_type = 'Lock'") != "1":
        assert time.time() < end, "the second writer did not wait for the key's lock"
        time.sleep(0.05)
    a.query("COMMIT;")
    t.join(30)
    assert "not greater than the key's current maximum" in res.get("b", ""), "the loser must be refused with a clear error, got: %r" % res.get("b")
    try:
        b.query("ROLLBACK;")
    except PsqlError:
        pass
    assert val("SELECT string_agg(seq::text, ',' ORDER BY id) FROM outbox.outbox WHERE key = 'race'") == "6", "only the winner remains"
    # the other interleaving: B waits and then has a HIGHER seq: both commit, seq order equals commit order
    a.query("BEGIN;" + ins("race", 7))
    res.clear()

    def hi():
        try:
            b.query("BEGIN;" + ins("race", 8) + "COMMIT;")
            res["b"] = "committed"
        except PsqlError as e:
            res["b"] = str(e)
    t = threading.Thread(target=hi)
    t.start()
    end = time.time() + 20
    while val("SELECT count(*) FROM pg_stat_activity WHERE application_name = 'wb1' AND wait_event_type = 'Lock'") != "1":
        assert time.time() < end, "the second writer did not wait"
        time.sleep(0.05)
    a.query("COMMIT;")
    t.join(30)
    assert res.get("b") == "committed", res
    assert val("SELECT string_agg(seq::text, ',' ORDER BY id) FROM outbox.outbox WHERE key = 'race'") == "6,7,8"
    a.close()
    b.close()


@case
def insert_under_repeatable_read_or_serializable_is_refused_and_opposite_key_orders_deadlock_is_detected():
    import threading
    reset()
    for lvl in ("REPEATABLE READ", "SERIALIZABLE"):
        w = sess("app_rw", "wiso")
        try:
            w.query("BEGIN ISOLATION LEVEL %s;" % lvl + ins("iso", 1))
            raise AssertionError("an insert under %s must be refused" % lvl)
        except PsqlError as e:
            assert "isolation is refused" in str(e), str(e)
        try:
            w.query("ROLLBACK;")
        except PsqlError:
            pass
        w.close()
    assert val("SELECT count(*) FROM outbox.outbox") == "0"
    a, b = sess("app_rw", "wda"), sess("app_rw", "wdb")
    a.query("BEGIN;" + ins("A", 1))
    b.query("BEGIN;" + ins("B", 1))
    res = {}

    def t(sess_, key, name):
        try:
            sess_.query(ins(key, 2) + "COMMIT;")
            res[name] = "committed"
        except PsqlError as e:
            res[name] = str(e)
    th = [threading.Thread(target=t, args=(a, "B", "a")), threading.Thread(target=t, args=(b, "A", "b"))]
    for x in th:
        x.start()
    for x in th:
        x.join(30)
    errs = [v for v in res.values() if v != "committed"]
    assert len(errs) == 1 and "deadlock detected" in errs[0], "exactly one writer must be aborted by deadlock detection: %s" % res
    for x in (a, b):
        try:
            x.query("ROLLBACK;")
        except PsqlError:
            pass
        x.close()


@case
def head_moves_when_a_head_is_published_or_discarded_and_a_published_row_cannot_be_unpublished():
    reset()
    w = sess("app_rw", "w")
    w.query("BEGIN;" + ins("h", 1) + ins("h", 2) + ins("h", 3) + "COMMIT;")
    w.close()
    assert val("SELECT string_agg(seq::text, ',' ORDER BY seq) FROM outbox.outbox WHERE key = 'h' AND head") == "1"
    r = sess("app_outbox_relay", "rh")
    r.query("UPDATE outbox.outbox SET published_at = now(), last_error = 'discarded by test' WHERE key = 'h' AND seq = 1;")
    assert val("SELECT string_agg(seq::text, ',') FROM outbox.outbox WHERE key = 'h' AND head") == "2", "discarding the head makes the next row the head"
    expect_error(r, "UPDATE outbox.outbox SET published_at = NULL WHERE key = 'h' AND seq = 1;", "never cleared")
    r.close()
    rc, out = run_relay("rhd", ("--once",))
    assert rc == 0, out
    assert [e["seq"] for e in events()] == [2, 3], [e["seq"] for e in events()]


@case
def the_definer_guard_is_not_callable_by_the_writer_and_a_pg_temp_shadow_cannot_hijack_it():
    reset()
    s = sess("postgres", "chk")
    for role in ("app_rw", "app_ro", "app_outbox_relay", "app_monitor"):
        assert s.query("SELECT has_function_privilege('%s', 'outbox.guard_insert()', 'EXECUTE')" % role)[0] == "f", role + " may execute the definer guard"
    assert s.query("SELECT has_function_privilege('public', 'outbox.guard_insert()', 'EXECUTE')")[0] == "f"
    s.close()
    w = sess("app_rw", "wshadow")
    expect_error(w, "SELECT outbox.guard_insert();", "permission denied")
    try:       # a shadow of a function the guard calls, in the temp schema: pg_catalog comes first in the guard's search_path
        w.query("CREATE FUNCTION pg_temp.pg_advisory_xact_lock(bigint) RETURNS void LANGUAGE sql AS 'SELECT 1';")
        shadow = True
    except PsqlError:
        shadow = False
        try:
            w.query("ROLLBACK;")
        except PsqlError:
            pass
    w.query("BEGIN;" + ins("shadow", 1))
    held = val("SELECT count(*) FROM pg_locks WHERE locktype = 'advisory' AND pid = (SELECT pid FROM pg_stat_activity WHERE application_name = 'wshadow')")
    w.query("COMMIT;")
    assert held != "0", "the guard's advisory lock was not taken (shadow created: %s)" % shadow
    w.close()


def in_thread(fn):
    import threading
    box = {}

    def run():
        try:
            box["r"] = fn()
        except PsqlError as e:
            box["e"] = str(e)
    t = threading.Thread(target=run)
    t.start()
    return t, box


def wait_blocked_or_done(t, app, secs=3.0):
    """True if the thread finished, False if its backend is waiting on a lock (checked for up to `secs`)."""
    end = time.time() + secs
    while time.time() < end:
        t.join(0.1)
        if not t.is_alive():
            return True
        if val("SELECT count(*) FROM pg_stat_activity WHERE application_name = '%s' AND wait_event_type = 'Lock'" % app) == "1":
            return False
    return not t.is_alive()


@case
def lost_promotion_a_publish_racing_an_open_writer_never_leaves_a_key_without_a_head():
    reset()
    w0 = sess("app_rw", "w0")
    w0.query("BEGIN;" + ins("K", 1) + "COMMIT;")                       # K/1 is the head
    # interleaving 1: the writer is open (K/2 inserted, head=false because K/1 is unpublished), then the relay marks K/1
    w = sess("app_rw", "wopen")
    w.query("BEGIN;" + ins("K", 2))
    r = sess("app_outbox_relay", "rmark")
    t, box = in_thread(lambda: r.query("BEGIN; UPDATE outbox.outbox SET published_at = now() WHERE key = 'K' AND seq = 1; COMMIT;"))
    done = wait_blocked_or_done(t, "rmark")
    w.query("COMMIT;")
    t.join(30)
    assert "e" not in box, box
    assert val("SELECT string_agg(seq::text, ',') FROM outbox.outbox WHERE key = 'K' AND published_at IS NULL AND head") == "2", \
        "interleaving 1: K/2 was committed after K/1 was published and no head was promoted (the key is stuck): relay_finished_without_waiting=%s" % done
    # interleaving 2: the relay marks first and is still open when the writer inserts K/3
    r.query("BEGIN; UPDATE outbox.outbox SET published_at = now() WHERE key = 'K' AND seq = 2;")
    w2 = sess("app_rw", "wopen2")
    t2, box2 = in_thread(lambda: w2.query("BEGIN;" + ins("K", 3) + "COMMIT;"))
    done2 = wait_blocked_or_done(t2, "wopen2")
    r.query("COMMIT;")
    t2.join(30)
    assert "e" not in box2, box2
    assert val("SELECT string_agg(seq::text, ',') FROM outbox.outbox WHERE key = 'K' AND published_at IS NULL AND head") == "3", \
        "interleaving 2: the writer inserted K/3 while K/2's publish was uncommitted and it never became head: writer_finished_without_waiting=%s" % done2
    for x in (w0, w, r, w2):
        x.close()


@case
def a_key_held_by_an_open_writer_is_delivered_again_and_never_lost_while_other_keys_flow():
    reset()
    w0 = sess("app_rw", "w0")
    w0.query("BEGIN;" + ins("K", 1) + ins("J1", 1) + ins("J2", 1) + "COMMIT;")
    w = sess("app_rw", "whold")
    w.query("BEGIN;" + ins("K", 2))                                    # the writer holds K's lock, uncommitted
    prom = os.path.join(WORK, "m.prom")
    rc, out = run_relay("rbusy", ("--max-cycles", "1", "--batch", "10", "--metrics-file", prom))
    assert rc == 0, out
    m = metrics_of(prom)
    assert m["outbox_relay_key_busy_total"] == 1 and m["outbox_relay_published_total"] == 2, m
    assert val("SELECT string_agg(key, ',' ORDER BY key) FROM outbox.outbox WHERE published_at IS NULL") == "K", "K/1 stays unpublished (and K/2 uncommitted is invisible to the relay): %s" % m
    assert sorted(e["key"] for e in events()) == ["J1", "J2", "K"], "K/1 reached the sink once already"
    first = [e for e in events() if e["key"] == "K"][0]
    w.query("COMMIT;")
    time.sleep(1.2)                                                    # the busy key's backoff (1 s) must pass: until then the head is not claimed again
    rc, out = run_relay("rbusy2", ("--once", "--batch", "10"))
    assert rc == 0, out
    ks = [e for e in events() if e["key"] == "K"]
    assert [e["seq"] for e in ks] == [1, 1, 2] and ks[0]["dedup_key"] == ks[1]["dedup_key"] == first["dedup_key"], "K/1 is delivered again with the same dedup_key, then K/2: %s" % [(e["seq"], e["dedup_key"][:8]) for e in ks]
    assert val("SELECT count(*) FROM outbox.outbox WHERE published_at IS NULL") == "0", "nothing is lost"
    w0.close()
    w.close()


def relay_module():
    import importlib.util
    sp = importlib.util.spec_from_file_location("relay_under_test", ARGS.relay)
    rm = importlib.util.module_from_spec(sp)
    sp.loader.exec_module(rm)
    return rm


@case
def lock_batch_holds_advisory_locks_only_on_the_batch_keys_even_on_a_sequential_scan():
    reset()
    su("INSERT INTO outbox.outbox (key, seq, topic, event_type, payload) SELECT 'lk' || g, 1, 't', 'e', '{}' FROM generate_series(1, 1200) g; ANALYZE outbox.outbox;")
    rm = relay_module()
    res = []
    # With the table small and the plan forced to a sequential scan, PostgreSQL 18 (hashed `id = ANY(..)`) happens to test the id first at the default
    # cost of the lock function, so the unprotected statement did not misbehave there (evidence: 40 and 600 ids, default cost). Its correctness depended
    # on the planner's relative cost of two quals, which an operator or an inlined function changes: at COST 0.0001 the lock function is evaluated first.
    # The statement must be immune to that: the batch rows are materialised before any lock is tried.
    try:
        for cost in ("100", "0.0001"):
            su("ALTER FUNCTION outbox.try_lock_key(text) COST %s;" % cost)
            for n in (40, 600):
                ids = val("SELECT string_agg(id::text, ',' ORDER BY id) FROM (SELECT id FROM outbox.outbox ORDER BY id LIMIT %d) x" % n)
                lock_sql = rm.LOCK_SQL.format(ids=ids)
                r = sess("app_outbox_relay", "rlock")
                try:
                    r.query("BEGIN; SET LOCAL enable_indexscan = off; SET LOCAL enable_bitmapscan = off; SET LOCAL enable_indexonlyscan = off;")
                    got = [x for x in r.query(lock_sql) if x.strip().isdigit()]
                    held = r.query("SELECT count(*) FROM pg_locks WHERE locktype = 'advisory' AND pid = pg_backend_pid() AND granted")[0]
                    r.query("ROLLBACK;")
                finally:
                    r.close()
                res.append((cost, n, len(got), held))
    finally:
        su("ALTER FUNCTION outbox.try_lock_key(text) COST 100;")
    print("  (try_lock_key cost, batch, ids returned, advisory locks held) on a forced sequential scan over 1200 keys: %s" % res)
    bad = ["cost %s, batch %d: %d ids returned, %s advisory locks held (every other key's writer would block until commit)" % (c, n, g, h) for c, n, g, h in res if g != n or h != str(n)]
    assert not bad, " || ".join(bad)


@case
def a_writer_of_a_claimed_key_is_not_delayed_by_a_slow_sink():
    reset()
    w0 = sess("app_rw", "w0")
    w0.query("BEGIN;" + ins("K", 1) + "COMMIT;")
    p = subprocess.Popen(relay_cmd("rslow", ("--once", "--batch", "10")), env=relay_env("rslow", SINK_SLEEP=3), stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    try:
        end = time.time() + 20
        while val("SELECT count(*) FROM pg_stat_activity WHERE application_name = 'rslow' AND state = 'idle in transaction' AND state_change < now() - interval '0.5 seconds'") != "1":     # inside the sink call
            assert time.time() < end and p.poll() is None, "the relay never reached its sink call"
            time.sleep(0.05)
        w = sess("app_rw", "wslow")
        t0 = time.time()
        try:
            w.query("BEGIN;" + ins("K", 2) + "COMMIT;")
            err = ""
        except PsqlError as e:
            err = str(e)
        dt = time.time() - t0
        w.close()
        out = p.communicate(timeout=60)[0].decode()
    finally:
        if p.poll() is None:
            p.kill()
    assert not err, "a writer of the claimed key failed after %.2f s while the relay was inside a 3 s sink call: %s" % (dt, err)
    assert dt < 1.0, "a writer of the claimed key waited %.2f s while the relay was inside a 3 s sink call" % dt
    assert p.returncode == 0 and val("SELECT count(*) FROM outbox.outbox WHERE published_at IS NULL") == "0", out
    print("  writer of a key claimed by a relay inside a 3 s sink call: %.3f s, no error" % dt)
    w0.close()


@case
def a_key_held_by_a_writer_that_stays_open_is_republished_at_most_once_per_backoff_window():
    reset()
    w0 = sess("app_rw", "w0")
    w0.query("BEGIN;" + ins("K", 1) + "COMMIT;")
    w = sess("app_rw", "whold2")
    w.query("BEGIN;" + ins("K", 2))                                    # the writer holds K's lock for the whole run
    prom = os.path.join(WORK, "m.prom")
    p = subprocess.Popen(relay_cmd("rbo", ("--poll-seconds", "0.05", "--metrics-file", prom, "--batch", "10")), env=relay_env("rbo"), stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    try:
        time.sleep(3.5)
    finally:
        p.send_signal(signal.SIGTERM)
        out = p.communicate(timeout=30)[0].decode()
    ks = [e for e in events() if e["key"] == "K"]
    m = metrics_of(prom)
    w.query("COMMIT;")
    w.close()
    w0.close()
    assert p.returncode == 0, out
    # base 1 s, doubling: deliveries at about 0 s, 1 s and 3 s inside the 3.5 s the writer stays open; without a backoff the head is delivered on every poll
    assert 2 <= len(ks) <= 3, "K/1 was delivered %d times in 3.5 s while its writer stayed open (busy marks: %s)" % (len(ks), m["outbox_relay_key_busy_total"])
    assert m["outbox_relay_key_busy_total"] == len(ks), m
    print("  a writer open for 3.5 s: K/1 delivered %d times (backoff 1 s doubling), key_busy_total %d" % (len(ks), m["outbox_relay_key_busy_total"]))


@case
def headless_probe_sees_a_planted_headless_key_costs_little_at_200000_rows_and_a_timeout_is_skipped_not_fatal():
    reset()
    w = sess("app_rw", "w")
    w.query("BEGIN;" + ins("H", 1) + ins("H", 2) + ins("G", 1) + "COMMIT;")
    w.close()
    su("SET session_replication_role = replica; INSERT INTO outbox.outbox (key, seq, topic, event_type, payload, head) SELECT 'k' || g, 1, 't', 'e', '{}', true FROM generate_series(1, 200000) g;")
    su("UPDATE outbox.outbox SET head = false WHERE key = 'H' AND seq = 1;")      # planted through the owner path: H has unpublished rows and no head
    su("VACUUM (ANALYZE) outbox.outbox;")
    rm = relay_module()
    pr = sess("app_outbox_relay", "plan")
    pr.query("BEGIN;")
    plan = pr.query("EXPLAIN (ANALYZE, BUFFERS) " + rm.HEADLESS_SQL)
    pr.query("ROLLBACK;")
    pr.close()
    buf = [x for x in plan if "Buffers:" in x][0].strip()
    exe = [float(x.split(":")[1].split()[0]) for x in plan if "Execution Time" in x][0]
    print("  headless probe at 200003 unpublished rows: %s, %.1f ms" % (buf, exe))
    assert exe < 2000, "the probe took %.0f ms at 200000 rows" % exe
    prom = os.path.join(WORK, "m.prom")
    rc, out = run_relay("rhl", ("--max-cycles", "1", "--invariant-seconds", "0", "--batch", "10", "--metrics-file", prom))
    assert rc == 0, out
    assert metrics_of(prom)["outbox_headless_keys"] == 1, "the planted headless key must be counted: %s" % metrics_of(prom)
    # a probe that exceeds its own timeout is skipped and counted: the relay keeps running and the gauge keeps its last value
    prom2 = os.path.join(WORK, "m2.prom")
    rc, out = run_relay("rhl2", ("--max-cycles", "2", "--invariant-seconds", "0", "--invariant-timeout-seconds", "0.001", "--batch", "10", "--metrics-file", prom2))
    m2 = metrics_of(prom2)
    assert rc == 0 and m2["outbox_relay_cycle_errors_total"] == 0 and m2["outbox_relay_invariant_skipped_total"] == 2, "rc=%s %s %s" % (rc, m2, out)
    assert m2["outbox_headless_keys"] == 0, "no value was measured in this run"


@case
def the_runbook_query_names_the_writer_that_holds_a_key_for_a_positive_and_a_negative_lock_id():
    import re
    reset()
    text = open(os.path.join(HERE, "..", "observability", "RUNBOOK.md")).read()
    sec = text.split("## OutboxKeyBusy", 1)[1].split("\n## ", 1)[0]
    sql = re.search(r"```sql\n(.*?)```", sec, re.S).group(1)
    keys = {}
    for i in range(60):
        k = "rb%d" % i
        keys.setdefault(val("SELECT (outbox.key_lock_id('%s') < 0)::text" % k), k)
        if len(keys) == 2:
            break
    assert len(keys) == 2, "setup: need a key of each sign: %s" % keys
    for sign, k in sorted(keys.items()):
        w = sess("app_rw", "wrb")
        w.query("BEGIN;" + ins(k, 1))
        rows = [x for x in su(sql.replace("<key>", k)) if x]
        w.query("ROLLBACK;")
        w.close()
        assert len(rows) == 1 and "|app_rw|wrb|idle in transaction|" in rows[0], "the RUNBOOK's holder query for a key with lock id negative=%s returned %s" % (sign, rows)
        assert not [x for x in su(sql.replace("<key>", k)) if x], "no holder once the writer is gone"


# ---- the lock functions' privileges (0003) -----------------------------------------------------------------
LOCK_FNS = ("outbox.lock_key(text)", "outbox.try_lock_key(text)")


def lock_acl_grantees(fn):
    return set(x for x in su("SELECT string_agg(DISTINCT coalesce(nullif(a.grantee, 0)::regrole::text, 'PUBLIC'), ',') FROM pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a WHERE p.oid = '%s'::regprocedure" % fn)[0].split(",") if x)


def upgrade_state_is_the_previous_release():
    """the state a database at ce80fda1 (0001 and 0002 only) has: rewound from a fully migrated one, left alone when --setup-upto 2 already made it"""
    if val("SELECT coalesce(max(version), 0) FROM app_meta.schema_migrations WHERE stream = 'outbox'") == "2":
        return
    su("DELETE FROM app_meta.schema_migrations WHERE stream = 'outbox' AND version >= 3;"
       "GRANT EXECUTE ON FUNCTION outbox.lock_key(text), outbox.try_lock_key(text) TO PUBLIC;"
       "REVOKE EXECUTE ON FUNCTION outbox.lock_key(text), outbox.try_lock_key(text) FROM app_outbox_relay;")


@case
def upgrade_from_the_previous_release_closes_the_lock_acl_with_one_applied_migration():
    upgrade_state_is_the_previous_release()
    s = sess("app_rw", "up")
    # the wrapper is callable (PUBLIC executes it before 0003) but the built-in under it is not (outbox-roles.sql): the lock still cannot be taken
    expect_error(s, "BEGIN; SELECT outbox.try_lock_key('hole');", "permission denied for function pg_try_advisory_xact_lock")
    s.close()
    rc, out = migrate("outbox", MIG_DIR)
    assert rc == 0 and "1 applied" in out and "0003_" in out, out
    s = sess("app_rw", "up2")
    expect_error(s, "BEGIN; SELECT outbox.try_lock_key('hole');", "permission denied for function")
    s.close()
    assert val("SELECT count(*) FROM app_meta.schema_migrations WHERE stream = 'outbox'") == str(len([f for f in os.listdir(MIG_DIR) if f.endswith(".sql")]))
    rc, out = migrate("outbox", MIG_DIR)
    assert rc == 0 and "0 applied" in out, out
    owner = val("SELECT pg_get_userbyid(proowner) FROM pg_proc WHERE oid = 'outbox.lock_key(text)'::regprocedure")
    for fn in LOCK_FNS:
        assert lock_acl_grantees(fn) == {owner, "app_outbox_relay"}, (fn, lock_acl_grantees(fn))


@case
def lock_functions_are_not_callable_by_public_and_each_role_that_needs_them_has_exactly_that():
    reset()
    owner = val("SELECT pg_get_userbyid(proowner) FROM pg_proc WHERE oid = 'outbox.lock_key(text)'::regprocedure")
    for fn in LOCK_FNS:
        got = lock_acl_grantees(fn)
        assert got == {owner, "app_outbox_relay"}, "%s is executable by %s, expected exactly its owner %s and app_outbox_relay" % (fn, sorted(got), owner)
    for role in ("app_rw", "app_ro", "app_monitor", "app_backup"):
        s = sess(role, "lk")
        for call in ("SELECT outbox.lock_key('x');", "SELECT outbox.try_lock_key('x');"):
            expect_error(s, "BEGIN;" + call, "permission denied for function" if role == "app_rw" else "permission denied")   # the roles without USAGE on the schema stop one step earlier
        s.close()
    # the writer needs no direct grant: the definer guard takes the lock on its behalf
    w = sess("app_rw", "wlk")
    w.query("BEGIN;" + ins("lk", 1) + "COMMIT;")
    w.close()
    r = sess("app_outbox_relay", "rlk")
    r.query("BEGIN; SELECT outbox.try_lock_key('x'); SELECT outbox.lock_key('y'); UPDATE outbox.outbox SET published_at = now() WHERE key = 'lk'; ROLLBACK;")   # the promote trigger takes lock_key as the relay
    r.close()
    m = sess("app_migrator", "mlk")
    m.query("BEGIN; SELECT outbox.try_lock_key('x'); SELECT outbox.lock_key('y'); ROLLBACK;")
    m.close()
    assert val("SELECT has_function_privilege('public', 'outbox.lock_key(text)', 'EXECUTE')") == "f"

ACL_CHECK = "/bootstrap-outbox/outbox-acl-check.sql"
LOCK_TAKERS = ("SELECT p.oid::regprocedure::text FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace "
               "WHERE n.nspname = 'pg_catalog' AND p.proname ~ '^pg_(try_)?advisory_(xact_)?lock(_shared)?$' ORDER BY 1")


def acl_check(role="app_ro"):
    """outbox/bootstrap/outbox-acl-check.sql as a role that only reads the catalog: (exit code, output)"""
    p = subprocess.run(["docker", "exec", "-i", ARGS.container, "sh", "-c",
                        pgpass_from_secret(ROLES[role]) + 'PGSSLMODE=require psql -X -q -v ON_ERROR_STOP=1 -h 127.0.0.1 -U %s -d app -f %s 2>&1'
                        % (role, ACL_CHECK)], capture_output=True, text=True, timeout=60)
    return p.returncode, p.stdout


def run_as(role, password, sql):
    """one statement as a real login (a password connection): (exit code, output)"""
    # the password travels on stdin (first line), never argv or the environment
    p = subprocess.run(["docker", "exec", "-i", ARGS.container, "sh", "-c",
                        PGPASS_SETUP + 'IFS= read -r pw; { printf \'*:*:*:*:\'; printf \'%s\\n\' "$pw" | ' + PGPASS_ESC
                        + '; } > "$PGPASSFILE"; unset pw; PGSSLMODE=require psql -X -q -At -h 127.0.0.1 -U ' + role + ' -d app -c "$1" 2>&1', "sh", sql],
                       input=password + "\n", capture_output=True, text=True, timeout=60)
    return p.returncode, p.stdout


def lock_acl_closed():
    """the state outbox-roles.sql leaves: the lock-taking functions are not PUBLIC's"""
    su("DO $b$ DECLARE f text; BEGIN FOR f IN %s LOOP EXECUTE format('REVOKE EXECUTE ON FUNCTION %%s FROM PUBLIC', f); END LOOP; END $b$;" % LOCK_TAKERS)


@case
def the_acl_check_passes_after_the_bootstrap_and_names_the_role_and_function_when_a_lock_is_open():
    reset()
    taking = [x for x in su(LOCK_TAKERS) if x]
    assert len(taking) == 16, taking                       # every overload of the sixteen, found through the catalog
    rc, out = acl_check()
    assert rc == 0 and "outbox-acl-check: OK" in out, (rc, out)
    assert acl_check("app_migrator")[0] == 0               # the verdict does not depend on who asks
    try:
        # (1) the bootstrap was skipped: the built-ins keep PUBLIC's default execute (state-identical to a database that never ran the revoke)
        for f in taking:
            su("GRANT EXECUTE ON FUNCTION %s TO PUBLIC;" % f)
        rc, out = acl_check()
        assert rc == 3 and "FAILED" in out, (rc, out)
        for f in taking:
            assert "role app_rw can execute %s (via PUBLIC)" % f in out, (f, out)
        assert "role app_outbox_relay can execute pg_advisory_lock(bigint) (via PUBLIC)" in out, out
        for ok_pair in ("app_outbox_relay can execute pg_advisory_xact_lock(bigint)", "app_outbox_relay can execute pg_try_advisory_xact_lock(bigint)",
                        "app_migrator can execute pg_advisory_lock(bigint)", "app_migrator can execute pg_try_advisory_xact_lock(bigint)"):
            assert ok_pair not in out, (ok_pair, out)      # exactly what outbox-roles.sql grants is not reported
        for ro in ("app_ro", "app_monitor", "app_backup"):   # not only writers: whoever can connect can stall a key
            assert "role %s can execute pg_advisory_lock(bigint) (via PUBLIC)" % ro in out, (ro, out)
        lock_acl_closed()
        assert acl_check()[0] == 0
        # (2) a later GRANT of ONE overload to PUBLIC re-opens it for every writer
        su("GRANT EXECUTE ON FUNCTION pg_catalog.pg_try_advisory_xact_lock_shared(integer, integer) TO PUBLIC;")
        rc, out = acl_check()
        assert rc == 3 and "role app_rw can execute pg_try_advisory_xact_lock_shared(integer,integer) (via PUBLIC)" in out, (rc, out)
        assert len([x for x in out.splitlines() if x.startswith("role ")]) == out.count("pg_try_advisory_xact_lock_shared(integer,integer) (via PUBLIC"), out
        lock_acl_closed()
        # (3) a role with INHERITED membership of a group that holds the grant; then the same membership without inheritance, then none
        su("CREATE ROLE obx_grp NOLOGIN; CREATE ROLE obx_member NOLOGIN; GRANT INSERT ON outbox.outbox TO obx_member;"
           "GRANT EXECUTE ON FUNCTION pg_catalog.pg_advisory_lock(bigint) TO obx_grp; GRANT obx_grp TO obx_member;")
        rc, out = acl_check()
        assert rc == 3 and "role obx_member can execute pg_advisory_lock(bigint) (via membership of obx_grp)" in out, (rc, out)
        assert "role obx_grp " not in out, out             # the group itself cannot write the outbox
        su("REVOKE obx_grp FROM obx_member; GRANT obx_grp TO obx_member WITH INHERIT FALSE;")
        assert acl_check()[0] == 0, acl_check()[1]         # no inheritance, no effective right
        su("REVOKE obx_grp FROM obx_member; GRANT obx_grp TO obx_member WITH INHERIT TRUE;")
        assert acl_check()[0] == 3
        su("REVOKE obx_grp FROM obx_member;")
        assert acl_check()[0] == 0
        # (4) a new writer holding the relay's own function directly: the relay's grant is the relay's
        su("CREATE ROLE obx_new NOLOGIN; GRANT INSERT ON outbox.outbox TO obx_new;")
        assert acl_check()[0] == 0                          # a new writer with nothing granted is fine
        su("GRANT EXECUTE ON FUNCTION pg_catalog.pg_advisory_xact_lock(bigint) TO obx_new;")
        rc, out = acl_check()
        assert rc == 3 and "role obx_new can execute pg_advisory_xact_lock(bigint) (via a direct grant)" in out, (rc, out)
        su("REVOKE EXECUTE ON FUNCTION pg_catalog.pg_advisory_xact_lock(bigint) FROM obx_new;")
        assert acl_check()[0] == 0
        # (5) ANY role that can connect, not only a writer: a read-only role handed a lock function, directly and through a group
        su("GRANT EXECUTE ON FUNCTION pg_catalog.pg_advisory_lock(bigint) TO app_ro;")
        rc, out = acl_check()
        assert rc == 3 and "role app_ro can execute pg_advisory_lock(bigint) (via a direct grant)" in out, (rc, out)
        su("REVOKE EXECUTE ON FUNCTION pg_catalog.pg_advisory_lock(bigint) FROM app_ro;")
        assert acl_check()[0] == 0
        su("GRANT EXECUTE ON FUNCTION pg_catalog.pg_try_advisory_lock(bigint) TO obx_grp; GRANT obx_grp TO app_monitor;")
        rc, out = acl_check()
        assert rc == 3 and "role app_monitor can execute pg_try_advisory_lock(bigint) (via membership of obx_grp)" in out, (rc, out)
        su("REVOKE obx_grp FROM app_monitor; REVOKE EXECUTE ON FUNCTION pg_catalog.pg_try_advisory_lock(bigint) FROM obx_grp;")
        # (6) a role whose only outbox right is a COLUMN-level INSERT or UPDATE (no login: only the table privileges make it a candidate)
        su("CREATE ROLE obx_col NOLOGIN; GRANT INSERT (topic) ON outbox.outbox TO obx_col;")
        assert acl_check()[0] == 0
        su("GRANT EXECUTE ON FUNCTION pg_catalog.pg_advisory_lock_shared(bigint) TO obx_col;")
        rc, out = acl_check()
        assert rc == 3 and "role obx_col can execute pg_advisory_lock_shared(bigint) (via a direct grant)" in out, (rc, out)
        su("DROP OWNED BY obx_col; DROP ROLE obx_col; CREATE ROLE obx_col NOLOGIN; GRANT UPDATE (topic) ON outbox.outbox TO obx_col; "
           "GRANT EXECUTE ON FUNCTION pg_catalog.pg_advisory_lock_shared(bigint) TO obx_col;")
        assert "role obx_col can execute pg_advisory_lock_shared(bigint)" in acl_check()[1]
        # (7) the roles the design requires to hold functions pass and are LISTED, never silently skipped
        su("DROP OWNED BY obx_col; DROP ROLE obx_col;")
        rc, out = acl_check()
        assert rc == 0, out
        for line in ("role app_outbox_relay may execute pg_advisory_xact_lock(bigint) (allowed by design)",
                     "role app_outbox_relay may execute pg_try_advisory_xact_lock(bigint) (allowed by design)",
                     "role app_migrator may execute pg_advisory_lock(bigint) (allowed by design)"):
            assert line in out, (line, out)
        assert "role app_rw may" not in out and "role app_ro may" not in out, out
        # (8) reachable by SET ROLE: a NOLOGIN group holds a function; a login role is a member WITHOUT inheritance but WITH the SET option
        su("CREATE ROLE obx_sg NOLOGIN; CREATE ROLE obx_lg LOGIN PASSWORD 'obxpw'; GRANT CONNECT ON DATABASE app TO obx_lg; GRANT EXECUTE ON FUNCTION pg_catalog.pg_advisory_lock(bigint) TO obx_sg;"
           "GRANT obx_sg TO obx_lg WITH INHERIT FALSE, SET TRUE;")
        assert val("SELECT has_function_privilege('obx_lg', 'pg_catalog.pg_advisory_lock(bigint)', 'EXECUTE')") == "f"      # no inheritance: the plain test says no
        assert val("SELECT pg_has_role('obx_lg', 'obx_sg', 'SET')") == "t"
        rc, out = run_as("obx_lg", "obxpw", "SELECT pg_advisory_lock(7)")
        assert "permission denied" in out, out                                                                        # as itself the login role cannot take a lock ...
        rc, out = run_as("obx_lg", "obxpw", "SET ROLE obx_sg; SELECT pg_advisory_lock(7); SELECT 'held'")
        assert rc == 0 and "held" in out, (rc, out)                                                       # ... after SET ROLE it does
        rc, out = acl_check()
        assert rc == 3 and "role obx_sg can execute pg_advisory_lock(bigint) (via a direct grant; reachable by SET ROLE from obx_lg)" in out, (rc, out)
        # the same membership with SET FALSE: no path, not flagged
        su("REVOKE obx_sg FROM obx_lg; GRANT obx_sg TO obx_lg WITH INHERIT FALSE, SET FALSE;")
        assert val("SELECT pg_has_role('obx_lg', 'obx_sg', 'SET')") == "f"
        assert acl_check()[0] == 0, acl_check()[1]
        # a chain: login -> group A -> group B, B holds the function, neither membership inherits, both allow SET
        su("REVOKE obx_sg FROM obx_lg; DROP OWNED BY obx_sg; DROP ROLE obx_sg; CREATE ROLE obx_ga NOLOGIN; CREATE ROLE obx_gb NOLOGIN;"
           "GRANT EXECUTE ON FUNCTION pg_catalog.pg_advisory_lock(bigint) TO obx_gb; GRANT obx_ga TO obx_lg WITH INHERIT FALSE, SET TRUE;"
           "GRANT obx_gb TO obx_ga WITH INHERIT FALSE, SET TRUE;")
        rc, out = acl_check()
        assert rc == 3 and "role obx_gb can execute pg_advisory_lock(bigint) (via a direct grant; reachable by SET ROLE from obx_lg)" in out, (rc, out)
        assert "role obx_ga " not in out, out
        su("REVOKE obx_gb FROM obx_ga;")
        assert acl_check()[0] == 0                          # a holder no login role can reach stays out
    finally:
        lock_acl_closed()
        su("DO $d$ DECLARE r text; BEGIN FOR r IN SELECT rolname FROM pg_roles WHERE rolname IN ('obx_grp', 'obx_member', 'obx_new', 'obx_col', 'obx_sg', 'obx_lg', 'obx_ga', 'obx_gb') LOOP "
           "EXECUTE format('DROP OWNED BY %I', r); EXECUTE format('DROP ROLE %I', r); END LOOP; END $d$;")
    rc, out = acl_check()
    assert rc == 0, out


@case
def the_server_is_the_variant_the_run_asked_for_and_the_overlay_works_on_it():
    want = os.environ.get("DBOUTBOX_VARIANT", "plain")
    ext = val("SELECT coalesce(string_agg(extversion, ','), '') FROM pg_extension WHERE extname = 'timescaledb'")
    assert (ext != "") == (want == "timescale"), "the run asked for the %s variant and the server has timescaledb %r" % (want, ext)
    assert val("SHOW shared_preload_libraries").startswith("timescaledb") == (want == "timescale"), val("SHOW shared_preload_libraries")
    # the overlay on this server: a writer's event commits with its business row, and the relay publishes it
    reset()
    w = sess("app_rw", "wv")
    w.query("BEGIN;" + ins("V", 1) + "COMMIT;")
    w.close()
    rc, out = run_relay("rv", ("--once",))
    assert rc == 0 and [e["key"] for e in events()] == ["V"], out
    print("  variant %s: server %s, timescaledb %s" % (want, val("SHOW server_version"), ext or "-"))


ADVISORY_ACQUIRE = "^pg_(try_)?advisory_(xact_)?lock(_shared)?$"      # every built-in that TAKES an advisory lock, both signatures (bigint | integer, integer)


@case
def a_role_cannot_take_a_keys_lock_through_the_built_in_advisory_functions():
    reset()
    fns = [x for x in su("SELECT oid::regprocedure::text FROM pg_proc WHERE pronamespace = 'pg_catalog'::regnamespace AND proname ~ '%s' ORDER BY 1" % ADVISORY_ACQUIRE) if x]
    assert len(fns) == 16, fns
    allowed = {"app_outbox_relay": {"pg_advisory_xact_lock(bigint)", "pg_try_advisory_xact_lock(bigint)"},
               "app_migrator": {"pg_advisory_xact_lock(bigint)", "pg_try_advisory_xact_lock(bigint)", "pg_advisory_lock(bigint)"}}
    bad = []
    for role in ("app_rw", "app_ro", "app_monitor", "app_backup", "app_outbox_relay", "app_migrator", "public"):
        can = {f for f in fns if val("SELECT has_function_privilege('%s', 'pg_catalog.%s', 'EXECUTE')" % (role, f)) == "t"}
        if can != allowed.get(role, set()):
            bad.append("%s may execute %s" % (role, sorted(can ^ allowed.get(role, set()))[:4]))
    assert not bad, "the built-in advisory lock functions must be executable exactly by the roles that need them: " + "; ".join(bad)
    # the attack itself: a writer-role session takes the key's lock around the wrapper, a writer of that key then waits for it (its 2 s lock_timeout)
    holder = sess("app_rw", "evil")
    try:
        expect_error(holder, "BEGIN; SELECT pg_advisory_xact_lock(outbox.key_lock_id('stolen'));", "permission denied for function pg_advisory_xact_lock")
        expect_error(holder, "BEGIN; SELECT pg_try_advisory_xact_lock(7);", "permission denied for function pg_try_advisory_xact_lock")
    finally:
        holder.close()
    # what the legitimate users still do
    r = sess("app_outbox_relay", "rl")
    r.query("BEGIN; SELECT outbox.try_lock_key('x'); SELECT outbox.lock_key('y'); ROLLBACK;")
    r.close()
    w = sess("app_rw", "wl")
    w.query("BEGIN;" + ins("al", 1) + "COMMIT;")
    w.close()


@case
def pg_dump_schema_only_carries_the_advisory_lock_revoke():
    p = subprocess.run(["docker", "exec", ARGS.container, "sh", "-c", pgpass_from_secret("db_superuser_password") + 'pg_dump -h /var/run/postgresql -U postgres -d app --schema-only'],
                       capture_output=True, text=True, timeout=60)
    assert p.returncode == 0, p.stderr[:300]
    out = p.stdout
    assert "REVOKE ALL ON FUNCTION pg_catalog.pg_advisory_lock(bigint) FROM PUBLIC;" in out, "the dump does not carry the revoke on the built-in advisory functions; the bootstrap is the only place it lives"
    assert "GRANT ALL ON FUNCTION pg_catalog.pg_advisory_xact_lock(bigint) TO app_outbox_relay;" in out


@case
def stress_writers_two_relays_and_cleanup_keep_one_head_per_key_and_per_key_order():
    import itertools
    import random
    import threading
    iters = int(os.environ.get("STRESS_N", "1"))
    for it in range(iters):
        reset()
        keys = ["s%d" % i for i in range(8)]
        counters = {k: itertools.count(1) for k in keys}
        committed, errs, viol = [], [], []
        stop = threading.Event()

        def writer(i):
            c = sess("app_rw", "sw%d" % i)
            rnd = random.Random(i * 1000 + it)
            while not stop.is_set():
                ks = sorted(rnd.sample(keys, rnd.choice([1, 2])))        # several keys always in the SAME order: no writer-writer deadlock
                seqs = [(k, next(counters[k])) for k in ks]
                try:
                    # the transaction stays OPEN across a relay cycle (the relays poll every 20 ms): a relay that publishes the key's previous
                    # head meanwhile must wait for this writer's key lock, or the promotion cannot see the row inserted here and the key loses its head
                    hold = rnd.choice([0.0, 0.03, 0.06, 0.12])
                    c.query("BEGIN;" + "".join(ins(k, q) for k, q in seqs) + ("SELECT pg_sleep(%s);" % hold if hold else "") + "COMMIT;")
                    committed.extend(seqs)
                except PsqlError as e:
                    if "not greater than" in str(e) or "deadlock" in str(e) or "lock timeout" in str(e):     # expected contention outcomes: the loser rolled back
                        try:
                            c.query("ROLLBACK;")
                        except PsqlError:
                            pass
                    else:
                        errs.append(str(e))
                        return
            c.close()
        discarded = []

        def discarder():
            # an operator discarding heads by marking them published (README: poison rows): this path reaches promote_head WITHOUT the relay's own
            # try-lock in front, so it is the stress participant that exercises the trigger's key lock against an open writer
            c = sess("app_outbox_relay", "sd")
            rnd = random.Random(7 + it)
            while not stop.is_set():
                try:
                    out = c.query("UPDATE outbox.outbox SET published_at = now() WHERE id = (SELECT id FROM outbox.outbox WHERE key = %s AND head AND published_at IS NULL LIMIT 1) RETURNING key || '/' || seq;" % pgsession.lit(rnd.choice(keys)))
                    discarded.extend(x for x in out if "/" in x)
                except PsqlError as e:
                    if "lock timeout" not in str(e) and "deadlock" not in str(e):
                        errs.append(str(e))
                        return
                    try:
                        c.query("ROLLBACK;")
                    except PsqlError:
                        pass
                time.sleep(0.01)
            c.close()
        ws = [threading.Thread(target=writer, args=(i,)) for i in range(4)] + [threading.Thread(target=discarder)]
        extra = ("--poll-seconds", "0.02", "--batch", "50", "--cleanup-seconds", "1", "--invariant-seconds", "1")
        procs = [subprocess.Popen(relay_cmd("sr%d" % i, extra, retention="1"), env=relay_env("sr%d" % i), stdout=subprocess.PIPE, stderr=subprocess.STDOUT) for i in range(2)]
        for t in ws:
            t.start()
        t_end = time.time() + 3
        while time.time() < t_end:
            n = val("SELECT count(*) FROM (SELECT key FROM outbox.outbox WHERE published_at IS NULL GROUP BY key HAVING NOT bool_or(head)) x")
            if n != "0":
                viol.append(n)
            time.sleep(0.25)
        stop.set()
        for t in ws:
            t.join(30)
        end = time.time() + 60
        end = min(end, time.time() + 15)                  # a healthy system drains in about a second; a stuck key is a failure, not a reason to wait a minute
        while val("SELECT count(*) FROM outbox.outbox WHERE published_at IS NULL") != "0" and time.time() < end and not viol:
            time.sleep(0.2)
        left = val("SELECT count(*) FROM outbox.outbox WHERE published_at IS NULL")
        for p in procs:
            p.send_signal(signal.SIGTERM)
        for p in procs:
            p.wait(timeout=30)
        assert not errs, "iteration %d: a writer failed with an unexpected error: %s" % (it, errs[:1])
        assert not viol, "iteration %d: a key with unpublished rows had NO head while the system ran: %s" % (it, viol[:3])
        assert left == "0", "iteration %d: %s rows still unpublished after the drain (a key without a head never drains)" % (it, left)
        assert all(p.returncode == 0 for p in procs), "iteration %d: a relay exited %s" % (it, [p.returncode for p in procs])
        assert val("SELECT count(*) FROM (SELECT key FROM outbox.outbox WHERE head AND published_at IS NULL GROUP BY key HAVING count(*) > 1) x") == "0"
        ev = events()
        seen, first = set(), {}
        for e in ev:
            seen.add((e["key"], e["seq"]))
            first.setdefault(e["key"], [])
            if (e["key"], e["seq"]) not in first[e["key"]]:
                first[e["key"]].append((e["key"], e["seq"]))
        gone = {(x.split("/")[0], int(x.split("/")[1])) for x in discarded}
        missing = [x for x in committed if x not in seen and x not in gone]
        assert not missing, "iteration %d: %d committed events never reached the sink, e.g. %s" % (it, len(missing), missing[:3])
        for k, lst in first.items():
            sq = [q for _, q in lst]
            assert sq == sorted(sq), "iteration %d: key %s first-delivered out of seq order: %s" % (it, k, sq[:12])
        print("  stress %d: %d committed, %d deliveries (%d duplicates), %d discarded by the operator thread, %d rows cleaned by the relays" % (it, len(committed), len(ev), len(ev) - len(seen), len(gone), len(committed) - int(val("SELECT count(*) FROM outbox.outbox"))))


@case
def two_heads_of_one_key_are_impossible_and_the_relay_cannot_set_head():
    reset()
    w = sess("app_rw", "w")
    w.query("BEGIN;" + ins("T", 1) + ins("T", 2) + "COMMIT;")
    w.close()
    r = sess("app_outbox_relay", "rhead")
    expect_error(r, "UPDATE outbox.outbox SET head = true WHERE key = 'T' AND seq = 2;", "cannot be set directly")
    r.close()
    try:                 # with the triggers out of the way (replica role) the UNIQUE index alone must still stop a second head
        su("SET session_replication_role = replica; UPDATE outbox.outbox SET head = true WHERE key = 'T' AND seq = 2;")
        raise AssertionError("two heads of one key were accepted by the table")
    except PsqlError as e:
        assert "duplicate key" in str(e) or "unique" in str(e).lower(), str(e)
    m = sess("app_migrator", "mrepair")        # the table owner may repair a head, under the key lock
    m.query("BEGIN; SELECT outbox.lock_key('T'); UPDATE outbox.outbox SET head = false WHERE key = 'T' AND seq = 1; UPDATE outbox.outbox SET head = true WHERE key = 'T' AND seq = 2; COMMIT;")
    assert val("SELECT string_agg(seq::text, ',') FROM outbox.outbox WHERE key = 'T' AND head") == "2"
    m.close()


@case
def per_key_order_the_earlier_seq_in_the_later_transaction_still_goes_first():
    reset()
    b, a = sess("app_rw", "wb"), sess("app_rw", "wa")
    b.query("BEGIN; SELECT pg_current_xact_id();")       # transaction B takes the LOWER txid
    a.query("BEGIN;" + ins("order:7", 1) + "COMMIT;")    # A (higher txid) writes seq 1 and commits first
    b.query(ins("order:7", 2) + "COMMIT;")               # B writes seq 2 afterwards (it took the aggregate's lock after A)
    assert val("SELECT string_agg(seq::text, ',' ORDER BY txid, id) FROM outbox.outbox") == "2,1", "setup: (txid, id) order must put seq 2 first"
    rc, out = run_relay("rk", ("--once", "--batch", "100"))
    assert rc == 0, out
    assert [e["seq"] for e in events()] == [1, 2], "per-key order broken: %s" % [e["seq"] for e in events()]
    a.close()
    b.close()


# ---- cleanup -------------------------------------------------------------------------------------------------
@case
def cleanup_removes_expired_published_rows_and_never_an_unpublished_one():
    reset()
    su("SET session_replication_role = replica; "
       "INSERT INTO outbox.outbox (key, seq, topic, event_type, payload, created_at, published_at) VALUES "
       "('old-pub', 1, 't', 'e', '{}', now() - interval '10 days', now() - interval '9 days'), "
       "('new-pub', 1, 't', 'e', '{}', now() - interval '1 minute', now() - interval '30 seconds'); "
       "INSERT INTO outbox.outbox (key, seq, topic, event_type, payload, created_at, status, attempts) VALUES "
       "('old-poison', 1, 't', 'e', '{}', now() - interval '10 days', 'poison', 5); "
       "INSERT INTO outbox.outbox (key, seq, topic, event_type, payload, created_at, next_attempt_at) VALUES "
       "('old-backoff', 1, 't', 'e', '{}', now() - interval '10 days', now() + interval '1 day');")
    prom = os.path.join(WORK, "m.prom")
    rc, out = run_relay("rcl", ("--once", "--metrics-file", prom), retention="3600")
    assert rc == 0, "the relay failed (a cleanup that tries to delete an unpublished row is refused by the table): " + out
    assert metrics_of(prom)["outbox_relay_cleaned_total"] == 1, "the metric must count the one deleted row (psql -q hides the DELETE tag): %s" % metrics_of(prom)
    left = sorted(val("SELECT string_agg(key, ',' ORDER BY key) FROM outbox.outbox").split(","))
    assert left == ["new-pub", "old-backoff", "old-poison"], "cleanup left %s" % left
    # the second line of defence: the relay role cannot delete an unpublished row by any statement
    r = sess("app_outbox_relay", "rdel")
    expect_error(r, "DELETE FROM outbox.outbox WHERE key = 'old-poison';", "never published")
    r.close()
    assert val("SELECT count(*) FROM outbox.outbox WHERE status = 'poison'") == "1"


@case
def cleanup_own_predicate_holds_with_the_delete_trigger_disabled():
    reset()
    su("SET session_replication_role = replica; "
       "INSERT INTO outbox.outbox (key, seq, topic, event_type, payload, created_at, published_at) VALUES "
       "('old-pub', 1, 't', 'e', '{}', now() - interval '10 days', now() - interval '9 days'); "
       "INSERT INTO outbox.outbox (key, seq, topic, event_type, payload, created_at, status, attempts) VALUES "
       "('old-poison', 1, 't', 'e', '{}', now() - interval '10 days', 'poison', 5); "
       "INSERT INTO outbox.outbox (key, seq, topic, event_type, payload, created_at, next_attempt_at) VALUES "
       "('old-backoff', 1, 't', 'e', '{}', now() - interval '10 days', now() + interval '1 day');")
    su("ALTER TABLE outbox.outbox DISABLE TRIGGER outbox_guard_delete;")      # the second layer is OFF: only the relay's own predicate is left
    try:
        rc, out = run_relay("rcl2", ("--once",), retention="3600")
    finally:
        su("ALTER TABLE outbox.outbox ENABLE TRIGGER outbox_guard_delete;")
    assert rc == 0, out
    left = sorted(val("SELECT string_agg(key, ',' ORDER BY key) FROM outbox.outbox").split(","))
    assert left == ["old-backoff", "old-poison"], "the relay's own cleanup statement deleted an unpublished row, or kept an expired one: %s" % left
    assert val("SELECT tgenabled FROM pg_trigger WHERE tgname = 'outbox_guard_delete'") == "O", "the trigger must be back on"


def claim_cost(label, limit=100):
    """EXPLAIN (ANALYZE, BUFFERS) of the relay's own claim statement, as the relay role; -> (buffers, exec_ms, plan lines)"""
    import importlib.util
    sp = importlib.util.spec_from_file_location("relay_under_test", ARGS.relay)
    rm = importlib.util.module_from_spec(sp)
    sp.loader.exec_module(rm)
    su("ANALYZE outbox.outbox;")
    r = sess("app_outbox_relay", "plan")
    r.query("BEGIN;")
    plan = r.query("EXPLAIN (ANALYZE, BUFFERS) " + rm.CLAIM_SQL.format(limit=limit).rstrip(";") + ";")
    r.query("ROLLBACK;")
    r.close()
    buf = int([x for x in plan if "Buffers: shared hit=" in x][0].split("shared hit=")[1].split()[0].rstrip(","))
    exe = [float(x.split(":")[1].split()[0]) for x in plan if "Execution Time" in x][0]
    node = [x.strip() for x in plan if "Index" in x or "Seq Scan" in x][:1]
    print("  claim cost [%s]: %d buffers, %.1f ms, %s" % (label, buf, exe, node[0][:90] if node else "?"))
    return buf, exe, plan


# the bounds asserted for a claim of 100 rows, whatever the data shape: O(batch), not O(rows) or O(keys)
BUF_BOUND, MS_BOUND = 5000, 500


@case
def claim_is_bounded_with_200000_distinct_pending_keys():
    reset()
    su("SET session_replication_role = replica; INSERT INTO outbox.outbox (key, seq, topic, event_type, payload, head) "
       "SELECT 'k' || g, 1, 't', 'e', '{}', true FROM generate_series(1, 200000) g;")
    buf, exe, plan = claim_cost("200k keys x 1 row")
    assert buf < BUF_BOUND and exe < MS_BOUND, "a claim over 200000 one-row keys touched %d buffers in %.0f ms (bounds %d / %d): %s" % (buf, exe, BUF_BOUND, MS_BOUND, plan[:5])
    rc, out = run_relay("rk200", ("--max-cycles", "3", "--poll-seconds", "0.05", "--batch", "100"), timeout=100)
    assert rc == 0, out
    assert val("SELECT count(*) FROM outbox.outbox WHERE published_at IS NOT NULL") == "300"


@case
def claim_cost_is_reported_when_200000_heads_are_all_backing_off():
    reset()
    su("SET session_replication_role = replica; INSERT INTO outbox.outbox (key, seq, topic, event_type, payload, head, next_attempt_at, attempts) "
       "SELECT 'k' || g, 1, 't', 'e', '{}', true, now() + interval '5 minutes', 1 FROM generate_series(1, 200000) g; "
       "INSERT INTO outbox.outbox (key, seq, topic, event_type, payload, head) VALUES ('due', 1, 't', 'e', '{}', true);")
    buf, exe, plan = claim_cost("200000 heads all in backoff + 1 due")
    print("  NOTE: heads that are backing off stay in the poll index until they publish or turn poison; this is the measured cost of that")
    assert exe < 5000, "claim time with every head in backoff: %.0f ms" % exe


@case
def hot_key_backlog_does_not_stall_other_keys_and_the_claim_stays_fast():
    reset()
    su("SET session_replication_role = replica; "
       "INSERT INTO outbox.outbox (key, seq, topic, event_type, payload, head) SELECT 'hot', g, 't', 'e', '{}', g = 1 FROM generate_series(1, 50000) g; "
       "INSERT INTO outbox.outbox (key, seq, topic, event_type, payload, head) SELECT 'other' || (g % 200), g, 't', 'e', '{}', g <= 200 FROM generate_series(1, 400) g;")
    buf, exe, plan = claim_cost("1 key x 50000 rows + 200 keys")
    assert buf < BUF_BOUND and exe < MS_BOUND, "the claim touched %d buffers in %.0f ms with a 50000-row hot key (bounds %d / %d): %s" % (buf, exe, BUF_BOUND, MS_BOUND, plan[:5])
    prom = os.path.join(WORK, "m.prom")
    rc, out = run_relay("rhot", ("--max-cycles", "4", "--poll-seconds", "0.05", "--batch", "1000", "--metrics-file", prom), timeout=100)
    assert rc == 0, "the relay failed against the hot key (statement_timeout 10s): " + out
    assert metrics_of(prom)["outbox_relay_cycle_errors_total"] == 0
    assert val("SELECT count(*) FROM outbox.outbox WHERE key LIKE 'other%' AND published_at IS NULL") == "0", "every other key is published within a few cycles"
    assert val("SELECT count(*) FROM outbox.outbox WHERE key = 'hot' AND published_at IS NOT NULL") == "4", "the hot key advances one row per cycle, in order"
    assert val("SELECT count(*) FROM outbox.outbox WHERE key = 'hot' AND head") == "1" and val("SELECT min(seq) FROM outbox.outbox WHERE key = 'hot' AND published_at IS NULL") == "5" \
        and val("SELECT seq FROM outbox.outbox WHERE key = 'hot' AND head") == "5", "the head moved with the publishes"


@case
def claim_is_bounded_with_a_hot_key_at_the_front_and_200000_keys_behind():
    reset()
    su("SET session_replication_role = replica; "
       "INSERT INTO outbox.outbox (key, seq, topic, event_type, payload, head) SELECT 'hot', g, 't', 'e', '{}', g = 1 FROM generate_series(1, 50000) g; "
       "INSERT INTO outbox.outbox (key, seq, topic, event_type, payload, head) SELECT 'k' || g, 1, 't', 'e', '{}', true FROM generate_series(1, 200000) g;")
    buf, exe, plan = claim_cost("hot key (50000, first in txid order) + 200000 keys")
    assert buf < BUF_BOUND and exe < MS_BOUND, "the claim touched %d buffers in %.0f ms (bounds %d / %d): %s" % (buf, exe, BUF_BOUND, MS_BOUND, plan[:5])
    rc, out = run_relay("rmix", ("--max-cycles", "3", "--poll-seconds", "0.05", "--batch", "100"), timeout=100)
    assert rc == 0, out
    assert val("SELECT count(*) FROM outbox.outbox WHERE key = 'hot' AND published_at IS NOT NULL") == "3", "the hot key advances one row per cycle"
    assert int(val("SELECT count(*) FROM outbox.outbox WHERE key <> 'hot' AND published_at IS NOT NULL")) >= 200


# ---- poison --------------------------------------------------------------------------------------------------
@case
def poison_a_refused_row_does_not_block_other_keys_and_is_surfaced():
    reset()
    w = sess("app_rw", "w")
    w.query("BEGIN;" + ins("bad:1", 1) + ins("bad:1", 2) + "".join(ins("good:%d" % i, 1) for i in range(5)) + "COMMIT;")
    w.close()
    prom = os.path.join(WORK, "m.prom")
    rc, out = run_relay("rp", ("--once", "--max-attempts", "3", "--backoff-base", "0", "--backoff-cap", "0", "--metrics-file", prom), SINK_REFUSE_PREFIX="bad:")
    assert rc == 0, out
    assert sorted(e["key"] for e in events()) == ["good:%d" % i for i in range(5)], "good keys must all flow: %s" % [e["key"] for e in events()]
    row = val("SELECT status || '/' || attempts || '/' || coalesce(last_error, '') FROM outbox.outbox WHERE key = 'bad:1' AND seq = 1")
    assert row.startswith("poison/3/") and "refuses" in row, row
    assert val("SELECT attempts FROM outbox.outbox WHERE key = 'bad:1' AND seq = 2") == "0", "the parked key's later row must not be attempted"
    m = metrics_of(prom)
    assert m["outbox_poison_rows"] == 1 and m["outbox_relay_publish_failures_total"] == 3 and m["outbox_relay_poisoned_total"] == 1, m
    assert m["outbox_backlog_rows"] == 1, "the parked later row is the backlog: %s" % m


# ---- roles ---------------------------------------------------------------------------------------------------
PRIVS = ("SELECT", "INSERT", "UPDATE", "DELETE", "TRUNCATE", "REFERENCES", "TRIGGER")
EXPECT = {"app_rw": {"INSERT"}, "app_outbox_relay": {"SELECT", "UPDATE", "DELETE"}, "app_backup": {"SELECT"},
          "app_ro": set(), "app_monitor": set(), "app_migrator": set(PRIVS), "app_owner": set(), "app_ledger": set()}  # the migrator owns what it creates


@case
def roles_the_exact_grant_set_on_the_outbox_table():
    s = sess("postgres", "grants")
    for role, want in EXPECT.items():
        got = {p for p in PRIVS if s.query("SELECT has_table_privilege('%s', 'outbox.outbox', '%s')" % (role, p))[0] == "t"}
        assert got == want, "%s holds %s on outbox.outbox, expected %s" % (role, sorted(got), sorted(want))
    pub = [p for p in PRIVS if s.query("SELECT has_table_privilege('public', 'outbox.outbox', '%s')" % p)[0] == "t"]
    s.close()
    assert not pub, "PUBLIC holds " + str(pub)
    assert val("SELECT has_schema_privilege('app_outbox_relay', 'app', 'USAGE')") == "f", "the relay role must not reach the app schema"
    assert val("SELECT count(*) FROM information_schema.role_table_grants WHERE grantee = 'app_outbox_relay' AND table_schema <> 'outbox'") == "0"
    assert val("SELECT rolsuper OR rolcreaterole OR rolcreatedb OR rolreplication OR rolbypassrls FROM pg_roles WHERE rolname = 'app_outbox_relay'") == "f"


@case
def roles_denied_statements_for_the_application_role():
    reset()
    s = sess("app_rw", "denied")
    s.query("BEGIN;" + ins("ok", 1) + "ROLLBACK;")      # INSERT is what it may do
    expect_error(s, "SELECT count(*) FROM outbox.outbox;", "permission denied")
    expect_error(s, "UPDATE outbox.outbox SET attempts = 1;", "permission denied")
    expect_error(s, "DELETE FROM outbox.outbox;", "permission denied")
    expect_error(s, "TRUNCATE outbox.outbox;", "permission denied")
    expect_error(s, "CREATE TABLE outbox.sneaky (x int);", "permission denied")
    expect_error(s, "INSERT INTO outbox.outbox (key, seq, topic, event_type, payload) VALUES ('r', 1, 't', 'e', '{}') RETURNING id;", "permission denied")
    # a forged row: already published, a poisoned status, an ancient txid: the trigger overrides all of it
    s.query("INSERT INTO outbox.outbox (key, seq, topic, event_type, payload, published_at, status, attempts, txid, created_at) "
            "VALUES ('forge', 1, 't', 'e', '{}', now(), 'poison', 9, '1'::text::xid8, '2000-01-01');")
    row = val("SELECT (published_at IS NULL)::text || status || attempts || (txid::text::bigint > 1)::text || (created_at > '2001-01-01')::text FROM outbox.outbox WHERE key = 'forge'")
    assert row == "truepending0truetrue", "the bookkeeping columns of a new row are forced: " + row
    s.close()


@case
def roles_denied_statements_for_the_relay_role():
    reset()
    su("SET session_replication_role = replica; INSERT INTO outbox.outbox (key, seq, topic, event_type, payload, published_at) VALUES ('p', 1, 't', 'e', '{}', now()), ('u', 1, 't', 'e', '{\"a\": 1}', NULL);")
    r = sess("app_outbox_relay", "rdeny")
    r.query("SELECT count(*) FROM outbox.outbox;")
    r.query("BEGIN; UPDATE outbox.outbox SET attempts = 1, last_error = 'x', status = 'pending' WHERE key = 'u'; ROLLBACK;")
    expect_error(r, "UPDATE outbox.outbox SET payload = '{}' WHERE key = 'u';", "immutable")
    expect_error(r, "UPDATE outbox.outbox SET key = 'v' WHERE key = 'u';", "immutable")
    expect_error(r, "UPDATE outbox.outbox SET txid = '1'::text::xid8 WHERE key = 'u';", "immutable")
    expect_error(r, "UPDATE outbox.outbox SET dedup_key = gen_random_uuid() WHERE key = 'u';", "immutable")
    expect_error(r, "DELETE FROM outbox.outbox WHERE key = 'u';", "never published")
    r.query("BEGIN; DELETE FROM outbox.outbox WHERE key = 'p'; ROLLBACK;")
    expect_error(r, "INSERT INTO outbox.outbox (key, seq, topic, event_type, payload) VALUES ('n', 1, 't', 'e', '{}');", "permission denied")
    expect_error(r, "TRUNCATE outbox.outbox;", "permission denied")
    expect_error(r, "SELECT * FROM app.live_orders;", "permission denied")
    expect_error(r, "CREATE TABLE outbox.sneaky (x int);", "permission denied")
    expect_error(r, "ALTER TABLE outbox.outbox ADD COLUMN z int;", "must be owner")
    expect_error(r, "DROP TABLE outbox.outbox;", "must be owner")
    expect_error(r, "SELECT * FROM app_meta.schema_migrations;", "permission denied")
    r.close()


@case
def roles_other_roles_have_no_door_to_the_outbox():
    reset()
    for role in ("app_ro", "app_monitor"):
        s = sess(role, "other")
        expect_error(s, "SELECT count(*) FROM outbox.outbox;", "permission denied")
        s.close()
    s = sess("app_backup", "bk")
    s.query("SELECT count(*) FROM outbox.outbox;")
    expect_error(s, "INSERT INTO outbox.outbox (key, seq, topic, event_type, payload) VALUES ('n', 1, 't', 'e', '{}');", "permission denied")
    s.close()
    m = sess("app_migrator", "mig")
    expect_error(m, "UPDATE app_meta.schema_migrations SET name = 'forged';", "permission denied")
    expect_error(m, "DELETE FROM app_meta.schema_migrations;", "permission denied")
    expect_error(m, "TRUNCATE app_meta.schema_migrations;", "permission denied")
    expect_error(m, "DROP TABLE app_meta.schema_migrations;", "must be owner")
    expect_error(m, "SELECT app_meta.record_migration('outbox', 99, 'forged', repeat('a', 64));", "next version is")
    expect_error(m, "INSERT INTO app_meta.schema_migrations (stream, version, name, checksum) VALUES ('outbox', 99, 'x', repeat('a', 64));", "permission denied")
    m.close()


# ---- the migration runner ------------------------------------------------------------------------------------
def migrate(stream, d, extra=(), timeout=90):
    argv = sh_argv("app_migrator", ROLES["app_migrator"], "migrate")
    p = subprocess.run(["python3", "-I", "-B", MIGRATE, "--stream", stream, "--dir", d, "--psql-argv-json", json.dumps(argv), *extra],
                       capture_output=True, text=True, timeout=timeout)
    return p.returncode, p.stdout + p.stderr


def runner_reset():
    """the runner cases use their own streams and app.rt_* tables; clear them so the cases can be re-run on one server"""
    su("DO $$ DECLARE t text; BEGIN FOR t IN SELECT tablename FROM pg_tables WHERE schemaname = 'app' AND tablename LIKE 'rt\\_%' LOOP "
       "EXECUTE format('DROP TABLE app.%I', t); END LOOP; END $$; DELETE FROM app_meta.schema_migrations WHERE stream LIKE 'rt%';")


def mkdir_with(name, files):
    d = os.path.join(WORK, name)
    os.makedirs(d, exist_ok=True)
    for f, body in files.items():
        open(os.path.join(d, f), "w").write(body)
    return d


@case
def runner_is_idempotent_and_records_the_real_outbox_migrations():
    rc, out = migrate("outbox", MIG_DIR)
    assert rc == 0 and "0 applied" in out, "the outbox migrations were applied by --setup; a second run applies none: " + out
    n = val("SELECT count(*) FROM app_meta.schema_migrations WHERE stream = 'outbox'")
    assert n == str(len([f for f in os.listdir(MIG_DIR) if f.endswith(".sql")])), n
    sums = val("SELECT string_agg(checksum, ',' ORDER BY version) FROM app_meta.schema_migrations WHERE stream = 'outbox'")
    import hashlib
    want = ",".join(hashlib.sha256(open(os.path.join(MIG_DIR, f), "rb").read()).hexdigest() for f in sorted(os.listdir(MIG_DIR)) if f.endswith(".sql"))
    assert sums == want, "the ledger holds the sha256 of each file"


@case
def runner_refuses_an_edited_applied_migration_and_applies_nothing():
    runner_reset()
    d = mkdir_with("edit1", {"0001_t.sql": "CREATE TABLE app.rt_edit (a int);\n", "0002_u.sql": "CREATE TABLE app.rt_edit2 (a int);\n"})
    rc, out = migrate("rtedit", d)
    assert rc == 0 and "2 applied" in out, out
    open(os.path.join(d, "0001_t.sql"), "w").write("CREATE TABLE app.rt_edit (a int, b int);\n")
    open(os.path.join(d, "0003_v.sql"), "w").write("CREATE TABLE app.rt_edit3 (a int);\n")
    rc, out = migrate("rtedit", d)
    assert rc == 1 and "checksum: 0001_t.sql changed after it was applied" in out, out
    assert val("SELECT count(*) FROM pg_tables WHERE tablename = 'rt_edit3'") == "0", "a refused run must apply nothing, even the new file"
    assert val("SELECT count(*) FROM app_meta.schema_migrations WHERE stream = 'rtedit'") == "2"
    os.unlink(os.path.join(d, "0002_u.sql"))
    rc, out = migrate("rtedit", d)
    assert rc == 1, out


@case
def runner_a_failing_migration_leaves_nothing_and_the_fixed_file_then_applies():
    runner_reset()
    d = mkdir_with("fail1", {"0001_ok.sql": "CREATE TABLE app.rt_f1 (a int);\n",
                             "0002_bad.sql": "CREATE TABLE app.rt_f2 (a int);\nCREATE TABLE app.rt_f2b (a int REFERENCES app.no_such_table (a));\n"})
    rc, out = migrate("rtfail", d)
    assert rc == 1 and "0002_bad.sql stopped with an error and was rolled back" in out, out
    assert val("SELECT count(*) FROM pg_tables WHERE tablename IN ('rt_f2', 'rt_f2b')") == "0", "the first statement of the failed file must not remain"
    assert val("SELECT string_agg(version::text, ',') FROM app_meta.schema_migrations WHERE stream = 'rtfail'") == "1", "only the good file is recorded; there is no dirty state"
    open(os.path.join(d, "0002_bad.sql"), "w").write("CREATE TABLE app.rt_f2 (a int);\n")
    open(os.path.join(d, "0002_bad.sql"), "w").write("CREATE TABLE app.rt_f2 (a int);\n")
    os.rename(os.path.join(d, "0002_bad.sql"), os.path.join(d, "0002_fixed.sql"))
    rc, out = migrate("rtfail", d)
    assert rc == 0 and "applied 0002_fixed.sql" in out, out


@case
def runner_refuses_before_connecting_what_the_classifier_refuses():
    runner_reset()
    for name, body, needle in (("txn", "BEGIN;\nCREATE TABLE app.rt_x (a int);\nCOMMIT;\n", "transaction control"),
                               ("grant", "CREATE TABLE app.rt_g (a int);\nGRANT ALL ON app.rt_g TO app_ro;\n", "GRANT"),
                               ("drop", "DROP TABLE app_meta.schema_migrations;\n", "DROP"),
                               ("meta", "CREATE TABLE app.rt_m (a int);\n\\! echo pwned\n", "meta-command"),
                               ("conc", "CREATE INDEX CONCURRENTLY i ON app.live_orders (status);\n", "CONCURRENTLY"),
                               ("definer", "CREATE FUNCTION app.f() RETURNS int LANGUAGE sql SECURITY DEFINER AS $$ SELECT 1 $$;\n", "SECURITY DEFINER"),
                               ("data", "UPDATE app.live_orders SET status = 'x';\n", "data changes"),
                               ("noifne", "-- migrate:no-transaction\nCREATE INDEX CONCURRENTLY rt_i ON app.live_orders (status);\n", "IF NOT EXISTS"),
                               ("unnamed", "-- migrate:no-transaction\nCREATE INDEX CONCURRENTLY IF NOT EXISTS ON app.live_orders (status);\n", "NAME"),
                               ("quoted", "-- migrate:no-transaction\nCREATE INDEX CONCURRENTLY IF NOT EXISTS \"MyIdx\" ON app.live_orders (status);\n", "NAME"),
                               ("schema", "-- migrate:no-transaction\nCREATE INDEX CONCURRENTLY IF NOT EXISTS rt_i ON public.live_orders (status);\n", "only app, outbox")):
        d = mkdir_with("ref_" + name, {"0001_x.sql": body})
        rc, out = migrate("rtref" + name[:4], d)
        assert rc == 1 and needle in out and "REFUSE: statements" in out, "%s: rc=%s %s" % (name, rc, out)
    assert val("SELECT count(*) FROM pg_tables WHERE tablename IN ('rt_x', 'rt_g', 'rt_m')") == "0"
    for name, files, needle in (("gap", {"0001_a.sql": "CREATE TABLE app.rt_a (a int);\n", "0003_c.sql": "CREATE TABLE app.rt_c (a int);\n"}, "gap: expected version 2"),
                                ("name", {"1_a.sql": "CREATE TABLE app.rt_a (a int);\n"}, "not NNNN_snake_case.sql"),
                                ("dup", {"0001_a.sql": "CREATE TABLE app.rt_a (a int);\n", "0001_b.sql": "CREATE TABLE app.rt_b (a int);\n"}, "duplicate")):
        d = mkdir_with("ref_" + name, files)
        rc, out = migrate("rtref" + name, d)
        assert rc == 1 and needle in out, "%s: %s" % (name, out)


@case
def runner_two_migrators_never_run_at_once():
    runner_reset()
    d = mkdir_with("race", {"0001_a.sql": "CREATE TABLE app.rt_race1 (a int);\n", "0002_b.sql": "CREATE TABLE app.rt_race2 (a int);\n"})
    # (a) the lock is held by another session: the migrator waits --lock-wait and exits 75
    holder = sess("app_migrator", "lockholder")
    holder.query("SELECT pg_advisory_lock(hashtext('app_meta.schema_migrations'));")
    t0 = time.time()
    rc, out = migrate("rtrace", d, ("--lock-wait", "2"))
    holder.close()
    assert rc == 75 and "another migration is running" in out and time.time() - t0 >= 2, "rc=%s %s" % (rc, out)
    assert val("SELECT count(*) FROM app_meta.schema_migrations WHERE stream = 'rtrace'") == "0"
    terminate("lockholder")
    # (b) two real runners started together: each file is applied exactly once between them
    argv = sh_argv("app_migrator", ROLES["app_migrator"], "migrate")
    cmd = ["python3", "-I", "-B", MIGRATE, "--stream", "rtrace", "--dir", d, "--psql-argv-json", json.dumps(argv)]
    ps = [subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True) for _ in range(2)]
    outs = [p.communicate(timeout=90)[0] for p in ps]
    assert [p.returncode for p in ps] == [0, 0], outs
    applied = sum(o.count("applied 000") for o in outs)
    assert applied == 2, "two files, applied exactly once in total, got %d: %s" % (applied, outs)
    assert val("SELECT count(*) FROM app_meta.schema_migrations WHERE stream = 'rtrace'") == "2"


@case
def runner_builds_an_index_on_a_populated_outbox_under_a_concurrent_writer_and_recovers_an_invalid_one():
    import threading
    runner_reset()
    reset()
    su("DROP INDEX IF EXISTS outbox.outbox_rt_topic_idx; DROP INDEX IF EXISTS outbox.outbox_rt_dup;")
    su("SET session_replication_role = replica; INSERT INTO outbox.outbox (key, seq, topic, event_type, payload, published_at) "
       "SELECT 'bulk' || (g % 50), g, 't' || (g % 2), 'e', '{}', now() FROM generate_series(1, 30000) g;")
    # an interrupted concurrent build leaves an INVALID index: a unique build over duplicate values fails exactly so
    try:
        su("CREATE UNIQUE INDEX CONCURRENTLY outbox_rt_dup ON outbox.outbox (topic);")
    except PsqlError:
        pass
    assert val("SELECT (NOT indisvalid)::text FROM pg_index WHERE indexrelid = 'outbox.outbox_rt_dup'::regclass") == "true", "setup: the failed build must leave an invalid index"
    d = mkdir_with("idx1", {"0001_idx.sql": "-- migrate:no-transaction\nSET lock_timeout = '3s';\nCREATE INDEX CONCURRENTLY IF NOT EXISTS outbox_rt_dup ON outbox.outbox (topic);\n"})
    stop, errs, n = [], [], [0]
    w = sess("app_rw", "widx")

    def writer():
        while not stop:
            try:
                w.query(ins("live%d" % n[0], 1))
                n[0] += 1
            except PsqlError as e:
                errs.append(str(e))
                return
    t = threading.Thread(target=writer)
    t.start()
    try:
        rc, out = migrate("rtidx", d)
    finally:
        stop.append(1)
        t.join(30)
    assert rc == 0 and "applied 0001_idx.sql" in out and "INVALID" in out, "rc=%s %s" % (rc, out)
    assert not errs, "the concurrent writer was blocked or failed during the build: %s" % errs[:1]
    assert n[0] > 0, "the writer made no progress during the build"
    assert val("SELECT indisvalid::text FROM pg_index WHERE indexrelid = 'outbox.outbox_rt_dup'::regclass") == "true"
    assert val("SELECT count(*) FROM app_meta.schema_migrations WHERE stream = 'rtidx'") == "1"
    su("DROP INDEX IF EXISTS outbox.outbox_rt_dup;")
    w.close()


@case
def a_prepared_transaction_stalls_the_horizon_and_the_lag_alert_expression_sees_it():
    import re
    reset()
    su("ROLLBACK PREPARED 'b41gid';") if val("SELECT count(*) FROM pg_prepared_xacts WHERE gid = 'b41gid'") == "1" else None
    su("SET session_replication_role = replica; BEGIN; INSERT INTO outbox.outbox (key, seq, topic, event_type, payload, created_at, head) "
       "VALUES ('prep', 1, 't', 'e', '{}', now() - interval '20 minutes', true); PREPARE TRANSACTION 'b41gid';")
    try:
        assert val("SELECT count(*) FROM pg_prepared_xacts WHERE gid = 'b41gid'") == "1", "setup: the prepared transaction must exist (max_prepared_transactions)"
        su("SET session_replication_role = replica; INSERT INTO outbox.outbox (key, seq, topic, event_type, payload, created_at, head) "
           "VALUES ('later', 1, 't', 'e', '{}', now() - interval '10 minutes', true);")
        prom = os.path.join(WORK, "m.prom")
        rc, out = run_relay("rprep", ("--once", "--metrics-file", prom))
        assert rc == 0, out
        assert events() == [], "a row newer than a prepared (in-doubt) transaction must wait: %s" % [e["key"] for e in events()]
        m = metrics_of(prom)
        rules = open(os.path.join(HERE, "..", "..", "observability", "alerts", "outbox.rules.yml")).read()
        thr = float(re.search(r"expr: outbox_oldest_unpublished_age_seconds > (\d+)", rules).group(1))
        assert m["outbox_oldest_unpublished_age_seconds"] > thr, "the OutboxLagHigh expression (> %s) must see the stall: %s" % (thr, m)
    finally:
        su("COMMIT PREPARED 'b41gid';") if val("SELECT count(*) FROM pg_prepared_xacts WHERE gid = 'b41gid'") == "1" else None
    rc, out = run_relay("rprep2", ("--once",))
    assert rc == 0, out
    assert [e["key"] for e in events()] == ["prep", "later"], "after the commit the earlier transaction's row goes first: %s" % [e["key"] for e in events()]


@case
def inserts_inside_savepoints_rolled_back_or_released_leave_exactly_the_committed_rows():
    reset()
    w = sess("app_rw", "wsp")
    w.query("BEGIN; SAVEPOINT a;" + ins("sp", 1) + "ROLLBACK TO a;" + ins("sp", 1) + "SAVEPOINT b;" + ins("sp", 2) + "RELEASE b;" + ins("sp", 3) + "SAVEPOINT c;" + ins("sp", 4) + "ROLLBACK TO c; COMMIT;")
    w.close()
    assert val("SELECT string_agg(seq::text, ',' ORDER BY seq) FROM outbox.outbox WHERE key = 'sp'") == "1,2,3", "rolled-back savepoint rows must vanish, released ones stay"
    assert val("SELECT count(DISTINCT txid) FROM outbox.outbox") == "1", "the txid is the TOP-LEVEL transaction's, whatever the savepoints"
    rc, out = run_relay("rsp", ("--once", "--batch", "100"))
    assert rc == 0, out
    assert [e["seq"] for e in events()] == [1, 2, 3]


@case
def a_sink_call_that_outlives_the_idle_in_transaction_timeout_loses_nothing():
    reset()
    w = sess("app_rw", "w")
    w.query("BEGIN;" + "".join(ins("k%d" % i, 1) for i in range(3)) + "COMMIT;")
    w.close()
    su("ALTER ROLE app_outbox_relay SET idle_in_transaction_session_timeout = '2s';")
    try:
        prom = os.path.join(WORK, "m.prom")
        rc, out = run_relay("rslow", ("--once", "--batch", "3", "--max-batch-seconds", "60", "--metrics-file", prom), SINK_SLEEP=4)
        assert rc != 0, "the server ends the idle transaction: the relay must report the failed cycle, not success: " + out
        assert val("SELECT count(*) FROM outbox.outbox WHERE published_at IS NULL") == "3", "nothing may be marked when the claim transaction was killed"
        assert metrics_of(prom)["outbox_relay_cycle_errors_total"] >= 1
    finally:
        su("ALTER ROLE app_outbox_relay SET idle_in_transaction_session_timeout = '60s';")
    rc, out = run_relay("rslow2", ("--once", "--batch", "3"))
    assert rc == 0, out
    assert val("SELECT count(*) FROM outbox.outbox WHERE published_at IS NULL") == "0"
    keys = {e["key"] for e in events()}
    assert keys == {"k0", "k1", "k2"}, "every row is delivered (a duplicate of the first is allowed): %s" % keys


@case
def runner_records_a_valid_index_left_by_a_run_that_died_before_the_ledger_row_without_building_again():
    runner_reset()
    su("DROP INDEX IF EXISTS app.rt_valid_idx;")
    su("CREATE INDEX CONCURRENTLY rt_valid_idx ON app.live_orders (status);")      # the state after a run died between the build and the ledger insert
    d = mkdir_with("idx2", {"0001_valid.sql": "-- migrate:no-transaction\nSET lock_timeout = '3s';\nCREATE INDEX CONCURRENTLY IF NOT EXISTS rt_valid_idx ON app.live_orders (status);\n"})
    rc, out = migrate("rtvalid", d)
    assert rc == 0 and "is valid and matches the file" in out and "applied 0001_valid.sql" in out, "rc=%s %s" % (rc, out)
    assert val("SELECT count(*) FROM pg_indexes WHERE indexname LIKE 'rt\\_valid\\_idx%'") == "1", "no second index may be built"
    assert val("SELECT count(*) FROM app_meta.schema_migrations WHERE stream = 'rtvalid'") == "1"
    rc, out = migrate("rtvalid", d)
    assert rc == 0 and "0 applied" in out, out
    su("DROP INDEX IF EXISTS app.rt_valid_idx;")
    # a DIFFERENT valid index under the file's name must be refused loudly, not recorded
    for stmt in ("CREATE INDEX CONCURRENTLY rt_valid_idx ON app.live_orders (id);", "CREATE UNIQUE INDEX CONCURRENTLY rt_valid_idx ON app.live_orders (status);",
                 "CREATE INDEX CONCURRENTLY rt_valid_idx ON app.live_orders (status) WHERE id > 5;"):
        runner_reset()
        su(stmt)
        rc, out = migrate("rtvalid2", d)
        assert rc == 1 and "NOT the one this file creates" in out, "%s -> rc=%s %s" % (stmt, rc, out)
        assert val("SELECT count(*) FROM app_meta.schema_migrations WHERE stream = 'rtvalid2'") == "0"
        su("DROP INDEX IF EXISTS app.rt_valid_idx;")


# the runner decides "this existing valid index is the one the file creates" by asking the server to print both definitions; a spelling the server
# normalises is accepted, a real difference is refused loudly (README, "An index that exists but is not the file's")
INDEX_FILE = "CREATE INDEX CONCURRENTLY IF NOT EXISTS rt_ixm_idx ON app.rt_ixm (a, b) WHERE c = 'pending';"
INDEX_HARMLESS = (
    ("an implicit btree written out", INDEX_FILE, "CREATE INDEX rt_ixm_idx ON app.rt_ixm USING btree (a, b) WHERE c = 'pending';"),
    ("default operator classes written out", INDEX_FILE, "CREATE INDEX rt_ixm_idx ON app.rt_ixm (a text_ops, b int4_ops) WHERE c = 'pending';"),
    ("default ordering and NULLS written out", INDEX_FILE, "CREATE INDEX rt_ixm_idx ON app.rt_ixm (a ASC NULLS LAST, b ASC NULLS LAST) WHERE c = 'pending';"),
    ("the predicate as the server re-prints it", INDEX_FILE, "CREATE INDEX rt_ixm_idx ON app.rt_ixm (a, b) WHERE ((c)::text = 'pending'::text);"),
    ("quoted columns, predicate and table", INDEX_FILE, "CREATE INDEX rt_ixm_idx ON app.\"rt_ixm\" (\"a\", \"b\") WHERE (\"c\" = 'pending');"),
    ("the FILE spells btree, opclasses and a cast", "CREATE INDEX CONCURRENTLY IF NOT EXISTS rt_ixm_idx ON app.rt_ixm USING btree (a text_ops, b int4_ops) WHERE (c = 'pending'::text);", "CREATE INDEX rt_ixm_idx ON app.rt_ixm (a, b) WHERE c = 'pending';"),
    ("the FILE in upper case with extra white space", "CREATE INDEX CONCURRENTLY IF NOT EXISTS rt_ixm_idx ON app.rt_ixm (A,   B)\n   WHERE C = 'pending';", "CREATE INDEX rt_ixm_idx ON app.rt_ixm (a, b) WHERE c = 'pending';"),
    ("the FILE names a schema-qualified opclass", "CREATE INDEX CONCURRENTLY IF NOT EXISTS rt_ixm_idx ON app.rt_ixm (a pg_catalog.text_ops, b) WHERE c = 'pending';", "CREATE INDEX rt_ixm_idx ON app.rt_ixm (a, b) WHERE c = 'pending';"),
    ("the FILE writes ASC NULLS LAST", "CREATE INDEX CONCURRENTLY IF NOT EXISTS rt_ixm_idx ON app.rt_ixm (a ASC NULLS LAST, b) WHERE c = 'pending';", "CREATE INDEX rt_ixm_idx ON app.rt_ixm (a, b) WHERE c = 'pending';"),
)
INDEX_REAL = (
    ("the same name on another table of the schema", "CREATE TABLE app.rt_other (LIKE app.rt_ixm); CREATE INDEX rt_ixm_idx ON app.rt_other (a, b) WHERE c = 'pending';"),
    ("columns in another order", "CREATE INDEX rt_ixm_idx ON app.rt_ixm (b, a) WHERE c = 'pending';"),
    ("another column", "CREATE INDEX rt_ixm_idx ON app.rt_ixm (a, d) WHERE c = 'pending';"),
    ("another predicate value", "CREATE INDEX rt_ixm_idx ON app.rt_ixm (a, b) WHERE c = 'poison';"),
    ("a wider predicate", "CREATE INDEX rt_ixm_idx ON app.rt_ixm (a, b) WHERE c = 'pending' AND d IS NOT NULL;"),
    ("no predicate", "CREATE INDEX rt_ixm_idx ON app.rt_ixm (a, b);"),
    ("unique", "CREATE UNIQUE INDEX rt_ixm_idx ON app.rt_ixm (a, b) WHERE c = 'pending';"),
    ("another access method", "CREATE INDEX rt_ixm_idx ON app.rt_ixm USING brin (a, b) WHERE c = 'pending';"),
    ("descending", "CREATE INDEX rt_ixm_idx ON app.rt_ixm (a DESC, b) WHERE c = 'pending';"),
    ("NULLS FIRST", "CREATE INDEX rt_ixm_idx ON app.rt_ixm (a NULLS FIRST, b) WHERE c = 'pending';"),
    ("another operator class", "CREATE INDEX rt_ixm_idx ON app.rt_ixm (a text_pattern_ops, b) WHERE c = 'pending';"),
    ("another collation", "CREATE INDEX rt_ixm_idx ON app.rt_ixm (a COLLATE \"C\", b) WHERE c = 'pending';"),
    ("an INCLUDE column", "CREATE INDEX rt_ixm_idx ON app.rt_ixm (a, b) INCLUDE (d) WHERE c = 'pending';"),
    ("a storage parameter", "CREATE INDEX rt_ixm_idx ON app.rt_ixm (a, b) WITH (fillfactor = 50) WHERE c = 'pending';"),
    ("an expression", "CREATE INDEX rt_ixm_idx ON app.rt_ixm (lower(a), b) WHERE c = 'pending';"),
)


def index_variant(i, file_stmt, existing):
    runner_reset()
    su("DROP TABLE IF EXISTS app.rt_ixm; CREATE TABLE app.rt_ixm (a text, b integer, c text, d timestamptz); ALTER TABLE app.rt_ixm OWNER TO app_migrator; " + existing)
    d = mkdir_with("ixm%d" % i, {"0001_ix.sql": "-- migrate:no-transaction\nSET lock_timeout = '3s';\n" + file_stmt + "\n"})
    return migrate("rtix%d" % i, d)


@case
def runner_index_match_accepts_harmless_spellings_and_refuses_every_real_difference():
    bad = []
    for i, (label, file_stmt, existing) in enumerate(INDEX_HARMLESS):
        rc, out = index_variant(i, file_stmt, existing)
        if not (rc == 0 and "is valid and matches the file" in out):
            bad.append("ACCEPT %s: rc=%s %s" % (label, rc, out.replace("\n", " ")[:700]))
    for j, (label, existing) in enumerate(INDEX_REAL, 100):
        rc, out = index_variant(j, INDEX_FILE, existing)
        if not (rc == 1 and "NOT the one this file creates" in out):
            bad.append("REFUSE %s: rc=%s %s" % (label, rc, out.replace("\n", " ")[:700]))
        elif "pg_get_indexdef" not in out and "differs" not in out:
            bad.append("the refusal of %s does not say what differs: %s" % (label, out.replace("\n", " ")[:700]))
    su("DROP TABLE IF EXISTS app.rt_ixm;")
    assert val("SELECT count(*) FROM pg_class WHERE relname LIKE 'migrate\\_probe\\_%'") == "0", "the probe's scratch table and index must be gone (one rolled-back transaction)"
    for b in bad:
        print("  wrong: " + b[:700])
    assert not bad, "%d of %d variants decided wrongly: %s" % (len(bad), len(INDEX_HARMLESS) + len(INDEX_REAL), " || ".join(bad[:2]))


# ---- graceful stop ---------------------------------------------------------------------------------------------
@case
def relay_sigterm_finishes_the_batch_and_reports_down():
    reset()
    prom = os.path.join(WORK, "m.prom")
    p = subprocess.Popen(relay_cmd("rterm", ["--poll-seconds", "0.1", "--metrics-file", prom]), env=relay_env("rterm"), stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    try:
        wait_for(prom, 30)
        assert metrics_of(prom)["outbox_relay_up"] == 1
        p.send_signal(signal.SIGTERM)
        p.wait(timeout=20)
    finally:
        if p.poll() is None:
            p.kill()
    assert p.returncode == 0 and metrics_of(prom)["outbox_relay_up"] == 0, "rc=%s" % p.returncode


def main():
    names = [f.__name__ for f in CASES]
    if ARGS.list:
        print("\n".join(names))
        return 0
    global WORK
    WORK = ARGS.workdir
    if ARGS.apply_sql:     # mutant mode for a migration-defined function: redefine the functions of the file as the superuser, no triggers
        import re
        t = open(ARGS.apply_sql).read()
        if "CREATE TABLE" in t:          # 0001: only the one-head index is (re)applied or dropped
            su("DROP INDEX IF EXISTS outbox.outbox_one_head_idx;" if "outbox_one_head_idx" not in t else
               "TRUNCATE outbox.outbox; CREATE UNIQUE INDEX IF NOT EXISTS outbox_one_head_idx ON outbox.outbox (key) WHERE head AND published_at IS NULL;")
            print("applied index state of %s" % ARGS.apply_sql)
            return 0
        if "ON FUNCTION pg_catalog.pg_advisory_xact_lock(bigint)" in t and "\\password" in t:     # outbox-roles.sql: only its privilege statements on the built-in advisory functions
            su("".join("GRANT EXECUTE ON FUNCTION pg_catalog.%s TO PUBLIC;" % f for f in [x for x in su("SELECT oid::regprocedure::text FROM pg_proc WHERE pronamespace = 'pg_catalog'::regnamespace AND proname ~ '%s'" % ADVISORY_ACQUIRE) if x]))
            su("\n".join(x for x in t.splitlines() if x.startswith(("REVOKE EXECUTE ON FUNCTION pg_catalog.", "GRANT EXECUTE ON FUNCTION pg_catalog."))))
            print("applied built-in advisory ACL of %s" % ARGS.apply_sql)
            return 0
        if "ON FUNCTION outbox.lock_key(text)" in t:      # 0003: the ACL itself; start from the previous release's ACL, then apply the file as written
            su("GRANT EXECUTE ON FUNCTION outbox.lock_key(text), outbox.try_lock_key(text) TO PUBLIC;"
               "REVOKE EXECUTE ON FUNCTION outbox.lock_key(text), outbox.try_lock_key(text) FROM app_outbox_relay;")
            su(t)
            print("applied ACL of %s" % ARGS.apply_sql)
            return 0
        t = re.sub(r"CREATE TRIGGER[^;]*;", "", re.sub(r"REVOKE EXECUTE[^;]*;", "", t)).replace("CREATE FUNCTION", "CREATE OR REPLACE FUNCTION")
        su(t)
        print("applied functions of %s" % ARGS.apply_sql)
        return 0
    os.makedirs(WORK, exist_ok=True)
    open(os.path.join(WORK, "sinkplug.py"), "w").write(SINK)
    if ARGS.setup:
        d = MIG_DIR
        if ARGS.setup_upto:
            d = os.path.join(WORK, "mig-upto")
            os.makedirs(d, exist_ok=True)
            for f in sorted(os.listdir(MIG_DIR)):
                if f.endswith(".sql") and int(f.split("_")[0]) <= ARGS.setup_upto:
                    shutil.copy(os.path.join(MIG_DIR, f), d)
        rc, out = migrate("outbox", d)
        print(("PASS" if rc == 0 else "FAIL") + " setup-migrate-outbox" + ("" if rc == 0 else ": " + out.replace("\n", " | ")[:400]))
        if rc != 0:
            return 1
        q("app_migrator", "CREATE TABLE IF NOT EXISTS app.live_orders (id integer PRIMARY KEY, status text NOT NULL);")
    sel = [f for f in CASES if not ARGS.only or f.__name__ in ARGS.only.split(",")]
    if ARGS.only and len(sel) != len(ARGS.only.split(",")):
        print("FAIL --only names a case that does not exist: " + ARGS.only)
        return 1
    ok = bad = 0
    for _ in range(max(1, ARGS.repeat)):
        for f in sel:
            t0 = time.time()
            try:
                f()
                print("PASS %s (%.1fs)" % (f.__name__, time.time() - t0))
                ok += 1
            except (AssertionError, PsqlError, subprocess.TimeoutExpired, OSError, KeyError) as e:
                print("FAIL %s: %s: %s" % (f.__name__, type(e).__name__, str(e).replace("\n", " | ")[:600]))
                bad += 1
    print("live: %d passed, %d failed (expected %d)" % (ok, bad, len(sel) * max(1, ARGS.repeat)))
    return 0 if bad == 0 and ok == len(sel) * max(1, ARGS.repeat) and ok > 0 else 1


WORK = ""
if __name__ == "__main__":
    sys.exit(main())
