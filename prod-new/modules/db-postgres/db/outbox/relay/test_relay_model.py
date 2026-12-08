#!/usr/bin/env python3
"""Hermetic tests of the relay's control flow against model.py (no database, no network, a fake clock).

  python3 -I -B test_relay_model.py            -> one `ok NAME` line per case, `N passed, M failed`, exit 1 on a failure
  python3 -I -B test_relay_model.py --list     -> the case names only (the selftest uses this for a manifest)

What this proves: the relay's own decisions. What it does NOT prove: the SQL (ordering, SKIP LOCKED against a real
server, the cleanup predicate): scripts/db-outbox-live.sh does, against PostgreSQL.
"""
import os
import re
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, "..", "..", "py"))
import model  # noqa: E402
import relay as R  # noqa: E402


class Broker:
    """A fake sink: records deliveries; fail_keys always refuses; hook runs inside publish (interleaving)."""

    def __init__(self):
        self.got, self.fail_keys, self.hook, self.crash_on_publish = [], set(), None, False

    def publish(self, msg):
        if msg["key"] in self.fail_keys:
            raise R.SinkError("refused")
        if self.hook:
            h, self.hook = self.hook, None
            h()
        self.got.append(msg)
        if self.crash_on_publish:
            raise model.Crash("killed during publish")

    def ids(self):
        return [m["id"] for m in self.got]


def mk(world, sink, owner="r1", **kw):
    return R.Relay(world.store(owner), sink, clock=lambda: world.now, **kw)


def drain(relay, limit=50):
    for _ in range(limit):
        if relay.cycle() == 0:
            return
    raise AssertionError("did not drain")


CASES = []


def case(f):
    CASES.append(f)
    return f


@case
def publishes_each_row_once_and_marks_after_ack():
    w, b = model.World(), Broker()
    for i in range(5):
        w.insert("k%d" % i, 1)
    r = mk(w, b)
    drain(r)
    assert sorted(b.ids()) == [1, 2, 3, 4, 5], b.ids()
    assert all(x["published_at"] is not None for x in w.rows)
    assert r.m.c["outbox_relay_published_total"] == 5
    assert b.got[0]["dedup_key"] and set(b.got[0]) == {"id", "key", "seq", "topic", "event_type", "payload", "headers", "dedup_key", "txid", "created_at"}


@case
def crash_between_publish_and_mark_duplicates_never_loses():
    w, b = model.World(), Broker()
    w.insert("a", 1)
    w.insert("b", 1)
    w.crash_at = "finish"
    try:
        mk(w, b).cycle()
        raise AssertionError("the crash did not propagate")
    except model.Crash:
        pass
    assert sorted(b.ids()) == [1, 2], "both were published before the crash"
    assert all(x["published_at"] is None for x in w.rows), "no row may be marked when the mark never ran"
    assert not w.locks, "the dead session's locks must be gone"
    r2 = mk(w, b, owner="r2")
    drain(r2)
    assert sorted(b.ids()) == [1, 1, 2, 2], "redelivered after the restart: a duplicate, not a hole: %s" % b.ids()
    assert all(x["published_at"] is not None for x in w.rows)


@case
def crash_during_publish_loses_nothing():
    w, b = model.World(), Broker()
    w.insert("a", 1)
    b.crash_on_publish = True
    try:
        mk(w, b).cycle()
    except model.Crash:
        pass
    assert w.rows[0]["published_at"] is None, "the row was marked although the publish never completed"
    b.crash_on_publish = False
    drain(mk(w, b, owner="r2"))
    assert b.ids().count(1) == 2 and w.rows[0]["published_at"] is not None


@case
def two_relays_never_take_the_same_row():
    w, b = model.World(), Broker()
    for i in range(6):
        w.insert("k%d" % i, 1)
    other = mk(w, Broker(), owner="r2", batch=3)
    inner = []
    b.hook = lambda: inner.append(other.cycle())      # runs while r1 holds its locks
    r1 = mk(w, b, owner="r1", batch=3)
    r1.cycle()
    assert inner == [3], "the second relay must get the other three rows, got %s" % inner
    first, second = sorted(b.ids()), sorted(other.sink.ids())
    assert not set(first) & set(second), "a row went to both relays: %s %s" % (first, second)
    assert sorted(first + second) == [1, 2, 3, 4, 5, 6]


@case
def a_failing_key_does_not_block_other_keys_and_parks_its_own():
    w, b = model.World(), Broker()
    w.all_heads = True                          # the claim hands out both rows of "bad": the relay must park the second itself
    w.insert("bad", 1)
    w.insert("bad", 2)
    w.insert("good", 1)
    b.fail_keys = {"bad"}
    r = mk(w, b, max_attempts=3)
    r.cycle()
    assert b.ids() == [3], "only the good key was delivered: %s" % b.ids()
    bad = [x for x in w.rows if x["key"] == "bad"]
    assert bad[0]["attempts"] == 1 and bad[1]["attempts"] == 0, "the second row of the failing key must be left untouched, not published and not failed"
    assert r.m.c["outbox_relay_publish_failures_total"] == 1


@case
def poison_after_max_attempts_is_skipped_counted_and_blocks_only_its_key():
    w, b = model.World(), Broker()
    w.insert("bad", 1)
    w.insert("bad", 2)
    w.insert("ok", 1)
    b.fail_keys = {"bad"}
    r = mk(w, b, max_attempts=3, backoff_base=1.0, backoff_cap=10.0)
    for _ in range(3):
        r.cycle()
        w.now += 100
    bad1 = w.rows[0]
    assert bad1["status"] == "poison" and bad1["attempts"] == 3
    b.fail_keys = set()
    drain(r)
    assert [x["published_at"] is not None for x in w.rows] == [False, False, True], "the poison row parks key 'bad' (order), 'ok' went out"
    assert r.m.c["outbox_relay_poisoned_total"] == 1
    r.refresh_stats()
    assert r.m.g["outbox_poison_rows"] == 1 and r.m.g["outbox_backlog_rows"] == 1


@case
def backoff_doubles_is_capped_and_a_row_is_not_retried_before_it_is_due():
    w, b = model.World(), Broker()
    w.insert("bad", 1)
    b.fail_keys = {"bad"}
    r = mk(w, b, max_attempts=50, backoff_base=2.0, backoff_cap=10.0)
    waits = []
    for _ in range(5):
        t = w.now
        r.cycle()
        waits.append(w.rows[0]["next_attempt_at"] - t)
        w.now = w.rows[0]["next_attempt_at"]
    assert waits == [2.0, 4.0, 8.0, 10.0, 10.0], waits
    w.rows[0]["next_attempt_at"] = w.now + 5
    assert r.cycle() == 0, "a row that is not due must not be claimed"


@case
def batch_is_bounded_and_the_hard_cap_is_enforced():
    w, b = model.World(), Broker()
    for i in range(250):
        w.insert("k%d" % i, 1)
    r = mk(w, b, batch=100)
    assert r.cycle() == 100 and len(b.got) == 100
    for bad in (0, 1001, -3):
        try:
            mk(w, b, batch=bad)
            raise AssertionError("batch %d was accepted" % bad)
        except ValueError:
            pass
    assert mk(w, b, batch=1000).batch == 1000


@case
def a_slow_sink_stops_the_batch_at_the_time_bound_and_leaves_the_rest_untouched():
    w = model.World()
    for i in range(10):
        w.insert("k%d" % i, 1)

    class Slow(Broker):
        def publish(self, msg):
            super().publish(msg)
            w.now += 4.0
    b = Slow()
    r = mk(w, b, max_batch_seconds=10.0)
    r.cycle()
    assert 0 < len(b.got) < 10, "the bound must stop the batch part-way: %d" % len(b.got)
    assert all(x["attempts"] == 0 for x in w.rows), "rows not attempted must not be counted as failures"
    assert not w.locks
    assert sum(1 for x in w.rows if x["published_at"] is not None) == len(b.got)


@case
def an_uncommitted_writer_holds_back_later_rows_the_relay_never_sees_them():
    w, b = model.World(), Broker()
    slow = w.writer()
    slow.insert("a", 1)                 # xid 100, not committed
    w.insert("b", 1)                    # xid 101, committed
    r = mk(w, b)
    assert r.cycle() == 0 and b.got == [], "a row newer than an open transaction must wait (horizon)"
    slow.commit()
    drain(r)
    assert b.ids() == [1, 2], "after the long transaction commits, its earlier row goes first: %s" % b.ids()


@case
def a_busy_key_backs_off_doubling_and_is_not_republished_inside_the_window():
    w, b = model.World(), Broker()
    w.insert("K", 1)
    wr = w.writer()
    wr.insert("K", 2)                             # the writer stays open the whole time
    r = mk(w, b)
    r.cycle()
    assert b.ids() == [1] and r.m.c["outbox_relay_key_busy_total"] == 1, "first delivery, then the key is busy"
    for _ in range(5):
        r.cycle()                                 # inside the 1 s window: the head is not claimed again
    assert b.ids() == [1] and r.m.c["outbox_relay_key_busy_total"] == 1, "no duplicate inside the backoff window: %s" % b.ids()
    w.now += 1.5
    r.cycle()
    assert b.ids() == [1, 1], "after the window the head is delivered again (a duplicate with the same dedup key, never a loss)"
    w.now += 1.5
    r.cycle()
    assert b.ids() == [1, 1], "the second window is 2 s: 1.5 s later it is still closed"
    w.now += 1.0
    r.cycle()
    assert b.ids() == [1, 1, 1], "the window doubled: 2 s"
    wr.commit()
    w.now += 100
    r.cycle()
    r.cycle()
    assert [x["seq"] for x in w.rows if x["published_at"] is not None] == [1, 2] and r.busy_n == {}, "a key whose writer is gone is marked and forgotten"


@case
def lost_promotion_without_the_key_lock_leaves_a_key_headless_and_with_it_does_not():
    for lock, expect_headless in ((False, 1), (True, 0)):
        w, b = model.World(), Broker()
        w.key_lock_enabled = lock
        w.insert("K", 1)                          # K/1 is the head, committed
        wr = w.writer()
        wr.insert("K", 2)                         # an open writer inserts K/2: head=False (K/1 is unpublished), still invisible
        r = mk(w, b)
        r.cycle()                                 # the relay publishes K/1 and tries to mark it while the writer is open
        wr.commit()
        w.now += 5                                # past the busy key's backoff (1 s)
        r.cycle()                                 # a later cycle (with the lock: the retry that now succeeds)
        r.cycle()
        st = w.store("probe")
        if lock:
            assert sorted(x["seq"] for x in w.rows if x["published_at"] is not None) == [1, 2], "with the lock K/1 is marked after the writer commits and K/2 follows: %s" % [(x["seq"], x["published_at"]) for x in w.rows]
            assert [e["seq"] for e in b.got] == [1, 1, 2], "K/1 is delivered again (a duplicate, never a loss), then K/2: %s" % [e["seq"] for e in b.got]
        else:
            assert [x["seq"] for x in w.rows if x["published_at"] is not None] == [1] and st.headless_keys() == 1, "without the lock K/2 never gets a head: it is stuck forever"
        assert st.headless_keys() == expect_headless


@case
def metrics_text_is_prometheus_and_lag_is_the_oldest_pending_age():
    w, b = model.World(), Broker()
    w.insert("a", 1)
    w.now += 30
    w.insert("b", 1)
    b.fail_keys = {"a", "b"}
    r = mk(w, b, backoff_base=1000)
    r.cycle()
    r.refresh_stats()
    assert r.m.g["outbox_backlog_rows"] == 2 and r.m.g["outbox_oldest_unpublished_age_seconds"] == 30.0
    txt = r.m.render()
    for ln in txt.strip().split("\n"):
        assert re.match(r"^(# TYPE [a-z_]+ (counter|gauge)|[a-z_]+ -?[0-9.]+)$", ln), ln
    with tempfile.TemporaryDirectory() as d:
        p = os.path.join(d, "m.prom")
        r.m.write(p)
        assert open(p).read() == txt and os.listdir(d) == ["m.prom"], "atomic write leaves no temp file"


@case
def sinks_file_fsync_plugin_and_unknown():
    with tempfile.TemporaryDirectory() as d:
        p = os.path.join(d, "e.jsonl")
        s = R.load_sink("file:" + p)
        s.publish({"id": 1})
        assert open(p).read() == '{"id": 1}\n'
        plug = os.path.join(d, "plug.py")
        open(plug, "w").write("class S:\n    def publish(self, m):\n        pass\n")
        assert R.load_sink("plugin:%s:S" % plug).publish({}) is None
    for bad in ("kafka:x", "file:", "plugin:rel.py:S"):
        try:
            R.load_sink(bad)
            raise AssertionError(bad + " accepted")
        except ValueError:
            pass


@case
def a_nonstandard_sink_exception_is_a_failed_delivery_not_a_dead_relay():
    w = model.World()
    w.insert("a", 1)

    class Buggy:
        def publish(self, m):
            raise KeyError("boom")
    r = mk(w, Buggy())
    r.cycle()
    assert w.rows[0]["attempts"] == 1 and "KeyError" in w.rows[0]["last_error"]


def main():
    if "--list" in sys.argv:
        print("\n".join(f.__name__ for f in CASES))
        return 0
    ok = bad = 0
    for f in CASES:
        try:
            f()
            print("ok   " + f.__name__)
            ok += 1
        except Exception as e:  # noqa: BLE001
            import traceback
            print("FAIL %s: %s: %s" % (f.__name__, type(e).__name__, e))
            traceback.print_exc(limit=-2, file=sys.stdout)
            bad += 1
    print("%d passed, %d failed" % (ok, bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
