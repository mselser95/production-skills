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
ARGS = A.parse_args()

MIG_DIR = os.path.join(HERE, "..", "migrations")
MIGRATE = os.path.join(HERE, "..", "..", "py", "migrate.py")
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


def sh_argv(user, secret, app, host="127.0.0.1"):
    ssl = "require" if host == "127.0.0.1" else "disable"
    return ["docker", "exec", "-i", ARGS.container, "sh", "-c",
            'PGAPPNAME=%s PGPASSWORD="$(cat /run/secrets/%s)" PGSSLMODE=%s PGCONNECT_TIMEOUT=5 exec psql -X -q -At -h %s -U %s -d app 2>&1' % (app, secret, ssl, host, user)]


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
    assert int(ev[0]["txid"]) < int(ev[1]["txid"]), "never a row behind one with a higher (txid, id)"
    w1.close()
    w2.close()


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
    rc, out = run_relay("rcl", ("--once",), retention="3600")
    assert rc == 0, "the relay failed (a cleanup that tries to delete an unpublished row is refused by the table): " + out
    left = sorted(val("SELECT string_agg(key, ',' ORDER BY key) FROM outbox.outbox").split(","))
    assert left == ["new-pub", "old-backoff", "old-poison"], "cleanup left %s" % left
    # the second line of defence: the relay role cannot delete an unpublished row by any statement
    r = sess("app_outbox_relay", "rdel")
    expect_error(r, "DELETE FROM outbox.outbox WHERE key = 'old-poison';", "never published")
    r.close()
    assert val("SELECT count(*) FROM outbox.outbox WHERE status = 'poison'") == "1"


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
                               ("data", "UPDATE app.live_orders SET status = 'x';\n", "data changes")):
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
    os.makedirs(WORK, exist_ok=True)
    open(os.path.join(WORK, "sinkplug.py"), "w").write(SINK)
    if ARGS.setup:
        rc, out = migrate("outbox", MIG_DIR)
        print(("PASS" if rc == 0 else "FAIL") + " setup-migrate-outbox" + ("" if rc == 0 else ": " + out.replace("\n", " | ")[:400]))
        if rc != 0:
            return 1
        q("app_migrator", "CREATE TABLE IF NOT EXISTS app.live_orders (id integer PRIMARY KEY, status text NOT NULL);")
    sel = [f for f in CASES if not ARGS.only or f.__name__ in ARGS.only.split(",")]
    if ARGS.only and len(sel) != len(ARGS.only.split(",")):
        print("FAIL --only names a case that does not exist: " + ARGS.only)
        return 1
    ok = bad = 0
    for f in sel:
        t0 = time.time()
        try:
            f()
            print("PASS %s (%.1fs)" % (f.__name__, time.time() - t0))
            ok += 1
        except (AssertionError, PsqlError, subprocess.TimeoutExpired, OSError, KeyError) as e:
            print("FAIL %s: %s: %s" % (f.__name__, type(e).__name__, str(e).replace("\n", " | ")[:600]))
            bad += 1
    print("live: %d passed, %d failed (expected %d)" % (ok, bad, len(sel)))
    return 0 if bad == 0 and ok == len(sel) and ok > 0 else 1


WORK = ""
if __name__ == "__main__":
    sys.exit(main())
