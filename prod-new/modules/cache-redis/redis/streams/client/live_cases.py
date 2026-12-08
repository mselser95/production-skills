"""live_cases.py - the adversarial cases of the work queue, run against a real server.

Usage: python3 -I -B live_cases.py <client-dir> [--only name[,name]] | seed <stream> <n> | count <stream>
Env: QHOST, QPORT, QCA (CA file), QSECRETS (dir holding streams_<user>_password).
Output: `PASS <case>: ...` / `FAIL <case>: ...` per assertion, last line `live-cases: PASS n FAIL m`.
`<client-dir>` holds streamq.py, so the lane can run a MUTATED copy of the client unchanged.
"""
import os
import sys
import threading
import time
import uuid

sys.path.insert(0, sys.argv[1])
import streamq as q  # noqa: E402

H, PORT = os.environ.get("QHOST", "valkey"), int(os.environ.get("QPORT", "6379"))
CA, SEC = os.environ["QCA"], os.environ["QSECRETS"]
RUN = uuid.uuid4().hex[:8]
passed = failed = 0


def conn(role):
    pw = open("%s/streams_%s_password" % (SEC, role)).read().strip()
    return q.Conn(H, PORT, CA, role, pw)


def ok(case, cond, what):
    global passed, failed
    if cond:
        passed += 1
        print("PASS %s: %s" % (case, what))
    else:
        failed += 1
        print("FAIL %s: %s" % (case, what))


def denied(c, *args):
    try:
        c.cmd(*args)
        return False
    except q.RespError as e:
        return e.text.startswith("NOPERM")


def mkc(stream, group, name, dlq, effects, handler, **kw):
    """A consumer: the `consumer` role for reads and acks, a second connection as `deadletter` for the dead letter."""
    return q.Consumer(conn("consumer"), conn("deadletter"), stream, group, name, dlq, effects, handler, **kw)


def LBL(cmd):
    return " ".join(str(x) for x in cmd[:3] if not str(x).startswith(("q:", "dlq:")))


def fresh(admin, tag, groups=("g",)):
    s = "q:%s-%s" % (tag, RUN)
    for g in groups:
        admin.cmd("XGROUP", "CREATE", s, g, "$", "MKSTREAM")
    return s, "dlq:%s-%s" % (tag, RUN)


def pending_ids(admin, s, g):
    r = admin.cmd("XPENDING", s, g)
    return [] if r[0] == 0 else [row[0] for row in admin.cmd("XPENDING", s, g, "-", "+", 1000)]


def ids(admin, s):
    return [e[0] for e in admin.cmd("XRANGE", s, "-", "+")]


class Effects(dict):
    """The consumer's own effect store (stands in for its database): idem key -> times applied."""


def apply_effect(eid, fields, effects):
    effects[fields["idem"]] = effects.get(fields["idem"], 0) + 1


def case_happy(admin):
    c = "happy"
    s, dlq = fresh(admin, "happy")
    p, eff = q.Producer(conn("producer")), Effects()
    for i in range(5):
        p.add(s, "k%d" % i, {"n": i})
    cons = mkc(s, "g", "c1", dlq, eff, apply_effect)
    got = cons.poll()
    ok(c, [r for _, r in got] == ["acked"] * 5, "5 entries delivered and acked")
    ok(c, [e for e in sorted(eff)] == ["k0", "k1", "k2", "k3", "k4"] and all(v == 1 for v in eff.values()), "each effect applied once")
    ok(c, [i for i, _ in got] == sorted((i for i, _ in got), key=q.idn), "first delivery is in id order")
    ok(c, admin.cmd("XPENDING", s, "g")[0] == 0, "nothing pending after the acks")
    try:
        p.add("q:never-provisioned-" + RUN, "x", {"n": 1})
        made = True
    except q.RespError:
        made = False
    ok(c, not made and admin.cmd("EXISTS", "q:never-provisioned-" + RUN) == 0, "a producer cannot create a stream (NOMKSTREAM): a typo in a stream name creates nothing")


def case_crash_redelivery(admin):
    c = "crash"
    s, dlq = fresh(admin, "crash")
    q.Producer(conn("producer")).add(s, "job1", {"n": 1})
    eff = Effects()
    c1 = mkc(s, "g", "c1", dlq, eff, apply_effect, min_idle_ms=1500)
    c2 = mkc(s, "g", "c2", dlq, eff, apply_effect, min_idle_ms=1500)
    held = c1.read_new()   # c1 receives the entry and "dies": never handles, never acks
    ok(c, len(held) == 1, "c1 holds the entry")
    ok(c, c2.poll() == [], "c2 does NOT get an entry c1 received a moment ago (idle < min-idle): no double holding")
    pend = admin.cmd("XPENDING", s, "g", "-", "+", 10)
    ok(c, len(pend) == 1 and pend[0][1] == "c1", "the entry is pending for c1 only")
    time.sleep(1.7)
    got = c2.poll()
    ok(c, [r for _, r in got] == ["acked"], "after min-idle c2 claims, handles and acks the entry c1 lost")
    ok(c, eff == {"job1": 1} and admin.cmd("XPENDING", s, "g")[0] == 0, "effect applied once, nothing pending")


def case_two_consumers_disjoint(admin):
    c = "disjoint"
    s, dlq = fresh(admin, "disj")
    p = q.Producer(conn("producer"))
    for i in range(200):
        p.add(s, "d%d" % i, {"n": i})
    seen = {"a": [], "b": []}

    def run(name):
        cons = mkc(s, "g", name, dlq, Effects(), apply_effect, count=7)
        while True:
            b = cons.read_new()
            if not b:
                return
            seen[name] += [i for i, _ in b]

    ts = [threading.Thread(target=run, args=(n,)) for n in ("a", "b")]
    [t.start() for t in ts]
    [t.join() for t in ts]
    A, B = set(seen["a"]), set(seen["b"])
    ok(c, not (A & B), "no entry was delivered to both consumers (%d / %d)" % (len(A), len(B)))
    ok(c, len(A | B) == 200 and len(seen["a"]) + len(seen["b"]) == 200, "every entry delivered exactly once across the two")
    rows = admin.cmd("XPENDING", s, "g", "-", "+", 1000)
    ok(c, len(rows) == 200 and len({r[0] for r in rows}) == 200, "the server's pending list names each entry once, with one owner")


def case_poison(admin):
    c = "poison"
    s, dlq = fresh(admin, "poison")
    p = q.Producer(conn("producer"))
    bad = p.add(s, "bad", {"n": "x"})
    p.add(s, "good", {"n": "y"})
    calls = []
    eff = Effects()

    def handler(eid, fields, effects):
        calls.append(fields["idem"])
        if fields["idem"] == "bad":
            raise ValueError("cannot parse")
        apply_effect(eid, fields, effects)

    cs = [mkc(s, "g", n, dlq, eff, handler, max_deliveries=3, min_idle_ms=300) for n in ("c1", "c2")]
    first = cs[0].poll()
    ok(c, dict((r for r in first)).get(bad) == "failed" and eff.get("good") == 1, "the poison entry does not block the group: the good entry behind it is handled in the same round")
    for _ in range(12):   # both consumers keep polling; every claim after min-idle is one more delivery
        time.sleep(0.35)
        for k in cs:
            k.poll()
        if admin.cmd("XLEN", dlq):
            break
    for _ in range(3):
        time.sleep(0.35)
        for k in cs:
            k.poll()
    dl = admin.cmd("XRANGE", dlq, "-", "+")
    ok(c, len(dl) == 1, "exactly one dead-letter entry (got %d)" % len(dl))
    f = q.pairs(dl[0][1]) if dl else {}
    ok(c, f.get("orig_id") == bad and f.get("orig.idem") == "bad" and "ValueError" in f.get("reason", "") and f.get("deliveries") == "3", "it carries the original id, the payload, the reason and the delivery count")
    ok(c, calls.count("bad") == 3, "the handler ran exactly max_deliveries (3) times on the poison entry (ran %d)" % calls.count("bad"))
    ok(c, admin.cmd("XPENDING", s, "g")[0] == 0, "the original is acked: nothing pending")


def case_trim(admin):
    c = "trim"
    s, dlq = fresh(admin, "trim", groups=("gA", "gB"))
    p = q.Producer(conn("producer"))
    eids = [p.add(s, "t%d" % i, {"n": i}) for i in range(20)]
    cons = mkc(s, "gA", "c1", dlq, Effects(), apply_effect, count=10)
    got = cons.read_new()                       # gA delivers 10
    for eid, _ in got[:4]:
        cons.c.cmd("XACK", s, "gA", eid)       # acks 4, leaves 6 pending, 10 undelivered
    j = q.Janitor(conn("janitor"))
    # gB has delivered nothing: its last-delivered is 0-0, so NOTHING may go
    ok(c, j.trim(s) == 0 and len(ids(admin, s)) == 20, "a second group that has read nothing holds the whole stream")
    gb = mkc(s, "gB", "b1", dlq, Effects(), apply_effect, count=100)
    for eid, _ in gb.read_new():
        gb.c.cmd("XACK", s, "gB", eid)         # gB acks everything
    j.trim(s)
    left = ids(admin, s)
    ok(c, left == eids[4:], "the janitor trimmed exactly the entries every group delivered and acked (kept %d of 20)" % len(left))
    pend = pending_ids(admin, s, "gA")
    ok(c, len(pend) == 6 and all(i in left for i in pend), "all 6 unacked entries of gA are still in the stream")
    ok(c, all(i in left for i in eids[10:]), "all undelivered entries are still in the stream")
    # control: the blind policy loses an unacked entry (the stream above is left alone)
    s2, _ = fresh(admin, "trimblind")
    p2 = q.Producer(conn("producer"))
    e2 = [p2.add(s2, "b%d" % i, {"n": i}) for i in range(10)]
    cc = mkc(s2, "g", "c1", dlq, Effects(), apply_effect, count=10)
    cc.read_new()
    admin.cmd("XTRIM", s2, "MAXLEN", 3)
    gone = [i for i in e2 if i not in ids(admin, s2)]
    pend2 = admin.cmd("XREADGROUP", "GROUP", "g", "c1", "STREAMS", s2, "0")[0][1]
    nil = [e[0] for e in pend2 if e[1] is None]
    ok(c, len(gone) == 7 and len(nil) == 7, "control: a blind XTRIM MAXLEN 3 DELETED 7 entries that were delivered and unacked (their payload is gone, only the pending record is left)")


def case_acl(admin):
    c = "acl"
    prod, cons, jan = conn("producer"), conn("consumer"), conn("janitor")
    s, dlq = fresh(admin, "acl")
    pid = q.Producer(prod).add(s, "a", {"n": 1})
    ok(c, bool(pid), "control: producer XADD on q:* works")
    for cmd in (("XDEL", s, pid), ("XTRIM", s, "MAXLEN", 0), ("DEL", s), ("XRANGE", s, "-", "+"), ("XREADGROUP", "GROUP", "g", "p", "STREAMS", s, ">"),
                ("XACK", s, "g", pid), ("XADD", "dlq:x-" + RUN, "*", "a", "b"), ("XADD", "other:x", "*", "a", "b"), ("XGROUP", "CREATE", s, "h", "$"), ("FLUSHALL",), ("KEYS", "*"), ("CONFIG", "GET", "maxmemory")):
        ok(c, denied(prod, *cmd), "producer denied: %s" % LBL(cmd))
    got = cons.cmd("XREADGROUP", "GROUP", "g", "c1", "STREAMS", s, ">")
    ok(c, got and got[0][1][0][0] == pid, "control: consumer XREADGROUP works")
    for cmd in (("XDEL", s, pid), ("XTRIM", s, "MAXLEN", 0), ("XTRIM", s, "MINID", "0"), ("DEL", s), ("UNLINK", s), ("XGROUP", "DESTROY", s, "g"), ("XGROUP", "DELCONSUMER", s, "g", "c1"),
                ("XGROUP", "CREATE", s, "h", "$"), ("XGROUP", "SETID", s, "g", "0"), ("XADD", "other:x", "*", "a", "b"), ("FLUSHALL",), ("KEYS", "*"), ("EVAL", "return 1", "0")):
        ok(c, denied(cons, *cmd), "consumer denied: %s" % LBL(cmd))
    ok(c, cons.cmd("XACK", s, "g", pid) == 1, "control: consumer XACK works")
    for cmd in (("XADD", s, "*", "a", "b"), ("XADD", s, "MAXLEN", 0, "*", "a", "b"), ("XADD", dlq, "*", "a", "b"), ("XADD", dlq, "MAXLEN", 0, "*", "a", "b")):
        ok(c, denied(cons, *cmd), "consumer has no append of any kind: %s" % LBL(cmd))
    dl = conn("deadletter")
    ok(c, bool(dl.cmd("XADD", dlq, "*", "a", "b")), "control: the deadletter user XADD to dlq:* works")
    for cmd in (("XADD", s, "*", "a", "b"), ("XDEL", dlq, "1-1"), ("XTRIM", dlq, "MAXLEN", 0), ("XREADGROUP", "GROUP", "g", "d", "STREAMS", s, ">"), ("XACK", s, "g", pid),
                ("XRANGE", dlq, "-", "+"), ("DEL", dlq), ("FLUSHALL",)):
        ok(c, denied(dl, *cmd), "deadletter denied: %s" % LBL(cmd))
    # RESIDUAL, observed (not a closed hole): XADD carries MAXLEN, the ACL cannot split it from the append, so the
    # producer role (+xadd on q:*) can delete the queue; the janitor design cannot protect against a writer.
    s3, _ = fresh(admin, "residual")
    e3 = q.Producer(prod).add(s3, "r", {"n": 1})
    cons.cmd("XREADGROUP", "GROUP", "g", "c1", "STREAMS", s3, ">")
    prod.cmd("XADD", s3, "NOMKSTREAM", "MAXLEN", 0, "*", "a", "b")
    ok(c, admin.cmd("XLEN", s3) == 0 and e3 not in ids(admin, s3), "RESIDUAL (observed): a producer XADD ... MAXLEN 0 deleted a delivered, unacknowledged entry")
    for cmd in (("XADD", s, "*", "a", "b"), ("XDEL", s, pid), ("XACK", s, "g", pid), ("XREADGROUP", "GROUP", "g", "j", "STREAMS", s, ">"), ("XAUTOCLAIM", s, "g", "j", 0, "0-0"),
                ("XRANGE", s, "-", "+"), ("DEL", s), ("XGROUP", "DESTROY", s, "g"), ("XGROUP", "CREATE", s, "h", "$"), ("XGROUP", "SETID", s, "g", "0"),
                ("XGROUP", "CREATECONSUMER", s, "g", "zz"), ("XTRIM", dlq, "MINID", "0"), ("FLUSHALL",)):
        ok(c, denied(jan, *cmd), "janitor denied: %s" % LBL(cmd))
    ok(c, isinstance(jan.cmd("XTRIM", s, "MINID", "0"), int), "control: janitor XTRIM on q:* works")
    ok(c, jan.cmd("XGROUP", "DELCONSUMER", s, "g", "nobody") == 0, "control: janitor XGROUP DELCONSUMER works")
    ok(c, jan.cmd("FCALL", "sweep_consumer", 1, s, "g", "nobody", 1000) == "absent", "control: janitor FCALL sweep_consumer works with exactly its grants (xinfo|consumers, xgroup|delconsumer)")
    for cmd in (("FCALL", "other_function", 1, s), ("FUNCTION", "LOAD", "REPLACE", "#!lua name=x\nredis.register_function('x', function() return 1 end)"), ("FUNCTION", "LIST"), ("FUNCTION", "DELETE", "streamguards"),
                ("FUNCTION", "FLUSH"), ("EVAL", "return 1", "0"), ("FCALL_RO", "sweep_consumer", 1, s, "g", "x", 1)):
        ok(c, denied(jan, *cmd), "janitor denied: %s" % LBL(cmd))


def case_dedup(admin):
    c = "dedup"
    s, dlq = fresh(admin, "dedup")
    p = q.Producer(conn("producer"))
    p.add(s, "same-key", {"n": 1})
    p.add(s, "same-key", {"n": 1})        # a producer retry after a lost reply: two entries, one idempotency key
    eff = Effects()
    crashed = []

    def handler(eid, fields, effects):
        apply_effect(eid, fields, effects)
        if not crashed:                   # the effect is applied, then the consumer dies before XACK
            crashed.append(eid)
            raise RuntimeError("crash after the effect, before the ack")

    cons = mkc(s, "g", "c1", dlq, eff, handler, min_idle_ms=300, max_deliveries=5)
    cons.poll()
    time.sleep(0.4)
    cons.poll()
    time.sleep(0.4)
    cons.poll()
    ok(c, eff == {"same-key": 1}, "the effect of a redelivered entry and of a producer retry is applied once (applied %s)" % dict(eff))
    ok(c, admin.cmd("XPENDING", s, "g")[0] == 0, "both entries are acked")


def case_deregister(admin):
    c = "deregister"
    s, dlq = fresh(admin, "dereg")
    p = q.Producer(conn("producer"))
    for i in range(2):
        p.add(s, "r%d" % i, {"n": i})
    eff = Effects()
    c1 = mkc(s, "g", "c1", dlq, eff, apply_effect, min_idle_ms=300)
    c2 = mkc(s, "g", "c2", dlq, eff, apply_effect, min_idle_ms=300)
    c1.read_new()
    j = q.Janitor(conn("janitor"))
    try:
        j.deregister(s, "g", "c1")
        refused = False
    except q.RespError:
        refused = True
    ok(c, refused and len(pending_ids(admin, s, "g")) == 2, "deregistering a consumer that holds pending entries is refused, the entries stay pending")
    time.sleep(0.4)
    c2.poll()
    ok(c, j.deregister(s, "g", "c1") == 0 and eff == {"r0": 1, "r1": 1}, "after c2 claimed and handled them, c1 is removed and nothing was lost")
    # control: the blind XGROUP DELCONSUMER of a consumer with pending entries loses them
    s2, _ = fresh(admin, "deregblind")
    q.Producer(conn("producer")).add(s2, "lost", {"n": 1})
    mkc(s2, "g", "c1", dlq, Effects(), apply_effect).read_new()
    lost = admin.cmd("XGROUP", "DELCONSUMER", s2, "g", "c1")
    ok(c, lost == 1 and admin.cmd("XPENDING", s2, "g")[0] == 0 and ids(admin, s2) != [], "control: a blind DELCONSUMER discarded the pending record of an entry nobody handled (%d lost)" % lost)


def case_ack_after_effect(admin):
    c = "ackorder"
    s, dlq = fresh(admin, "ackorder")
    q.Producer(conn("producer")).add(s, "flaky", {"n": 1})
    eff, calls = Effects(), []

    def handler(eid, fields, effects):
        calls.append(eid)
        if len(calls) == 1:
            raise OSError("crash before the effect")
        apply_effect(eid, fields, effects)

    cons = mkc(s, "g", "c1", dlq, eff, handler, min_idle_ms=300, max_deliveries=5)
    for _ in range(3):
        cons.poll()
        time.sleep(0.4)
    ok(c, eff == {"flaky": 1}, "an entry whose handler crashed before the effect is redelivered and its effect applied once (effects %s)" % dict(eff))


def case_oom(admin):
    c = "oom"
    s, dlq = fresh(admin, "oom")
    p = q.Producer(conn("producer"))
    p.add(s, "before", {"n": 1})
    cons = mkc(s, "g", "c1", dlq, Effects(), apply_effect)
    cons.read_new()
    admin.cmd("CONFIG", "SET", "maxmemory", 1048576)
    try:
        try:
            p.add(s, "refused", {"n": 2})
            refused = False
        except q.RespError as e:
            refused = e.text.startswith("OOM")
        ok(c, refused, "noeviction: XADD at maxmemory answers OOM (backpressure), it does not evict or trim")
        ok(c, admin.cmd("XLEN", s) == 1, "the entries already queued are all still there")
    finally:
        admin.cmd("CONFIG", "SET", "maxmemory", 268435456)
    ok(c, bool(p.add(s, "after", {"n": 3})), "after maxmemory is restored XADD works again")


def case_owner_lost(admin):
    c = "ownerlost"
    s, dlq = fresh(admin, "ownerlost")
    p = q.Producer(conn("producer"))
    e1 = p.add(s, "o1", {"n": 1})
    e2 = p.add(s, "o2", {"n": 2})
    calls = []

    def slow_then_fast(name):
        def h(eid, fields, effects):
            calls.append((name, fields["idem"]))
            if name == "c1" and fields["idem"] == "o1":
                time.sleep(1.6)            # c1 is still on entry 1 when entry 2 has idled past min-idle
            if name == "c2" and fields["idem"] == "o1":
                time.sleep(1.5)            # c2 holds entry 1 while c1 finishes it
            apply_effect(eid, fields, effects)
        return h

    eff1, eff2 = Effects(), Effects()
    c1 = mkc(s, "g", "c1", dlq, eff1, slow_then_fast("c1"), min_idle_ms=1000, count=2)
    c2 = mkc(s, "g", "c2", dlq, eff2, slow_then_fast("c2"), min_idle_ms=1000, count=2)
    res = {}
    t1 = threading.Thread(target=lambda: res.__setitem__("c1", c1.poll()))
    t1.start()
    time.sleep(1.2)                         # both entries are now idle >= min-idle, c1 is inside the handler of entry 1
    t2 = threading.Thread(target=lambda: res.__setitem__("c2", c2.poll()))
    t2.start()
    time.sleep(0.8)                         # t ~ 2.0 s: c1 has finished entry 1 (1.6 s) and decided about its ack; c2 is inside entry 1
    pend = {r[0]: r[1] for r in admin.cmd("XPENDING", s, "g", "-", "+", 10)}
    ok(c, pend.get(e1) == "c2", "a late owner's XACK did not drop the new owner's pending record while the new owner is still on the entry (owner %s)" % pend.get(e1))
    t1.join()
    t2.join()
    ok(c, [n for n, i in calls if i == "o2"] == ["c2"], "entry 2 ran once, on its new owner: the old owner skipped it ('lost') instead of running it concurrently (runs: %s)" % [n for n, i in calls if i == "o2"])
    ok(c, dict(res.get("c1", [])).get(e2) == "lost" and dict(res.get("c1", [])).get(e1) == "lost-after-effect", "c1 reports lost / lost-after-effect: %s" % res.get("c1"))
    ok(c, admin.cmd("XPENDING", s, "g")[0] == 0, "everything is acked in the end, by the owner")


def case_claim_cursor(admin):
    c = "claimcursor"
    s, dlq = fresh(admin, "cursor")
    p = q.Producer(conn("producer"))
    eids = [p.add(s, "k%d" % i, {"n": i}) for i in range(151)]
    c1 = mkc(s, "g", "c1", dlq, Effects(), apply_effect, count=200)
    c1.read_new()                           # 151 delivered to c1
    time.sleep(1.3)
    admin.cmd("XCLAIM", s, "g", "c9", 0, *eids[:150])   # the first 150 are busy again (idle reset), entry 151 stays idle
    eff = Effects()
    c2 = mkc(s, "g", "c2", dlq, eff, apply_effect, min_idle_ms=1000, count=10)
    got = c2.claim_idle()
    ok(c, [i for i, _ in got] == [eids[150]], "the idle entry behind 150 busy pending ones is claimed (XAUTOCLAIM cursor followed): %s" % [i for i, _ in got])


def case_crash_loop_cap(admin):
    c = "crashloop"
    s, dlq = fresh(admin, "crashloop")
    q.Producer(conn("producer")).add(s, "loop", {"n": 1})
    calls = []
    cons = mkc(s, "g", "c1", dlq, Effects(), lambda e, f, ef: calls.append(e), max_deliveries=2, min_idle_ms=300)
    cons.read_new()                         # delivery 1, the consumer "crashes" before its handler
    time.sleep(0.4)
    cons.claim_idle()                       # a restarted worker (new name in real life) claims it, crashes: delivery 2
    time.sleep(0.4)
    cons.claim_idle()                       # and again: delivery 3
    time.sleep(0.4)
    got = cons.poll()                       # the claim is delivery 4 > cap 2
    dl = admin.cmd("XRANGE", dlq, "-", "+")
    ok(c, [r for _, r in got] == ["dead"] and calls == [], "a crash-looping entry past the cap is dead-lettered WITHOUT running the handler (results %s, handler calls %d)" % (got, len(calls)))
    ok(c, len(dl) == 1 and "max-deliveries-exceeded" in q.pairs(dl[0][1]).get("reason", ""), "one dead letter with reason max-deliveries-exceeded")
    ok(c, admin.cmd("XPENDING", s, "g")[0] == 0, "the original is acked")


def case_dlq_append_fails(admin):
    c = "dlqfail"
    s, dlq = fresh(admin, "dlqfail")
    p = q.Producer(conn("producer"))
    bad = p.add(s, "bad", {"n": 1})

    def boom(eid, fields, effects):
        raise ValueError("poison")

    # the dead-letter connection is the CONSUMER role, which has no XADD: the append is refused
    cons = q.Consumer(conn("consumer"), conn("consumer"), s, "g", "c1", dlq, Effects(), boom, max_deliveries=1, min_idle_ms=300)
    first = cons.poll()
    ok(c, [r for _, r in first] == ["dead-failed"], "a failing dead-letter append is reported, not raised: %s" % first)
    ok(c, pending_ids(admin, s, "g") == [bad] and admin.cmd("XLEN", dlq) == 0, "the original stays PENDING (never acked unarchived) and no dead letter exists")


def names_of(admin, s, g="g"):
    return sorted(q.pairs(r)["name"] for r in admin.cmd("XINFO", "CONSUMERS", s, g))


def tj(min_idle=1000):
    """A janitor whose sweep bound may sit below the floor: the explicitly named test override, never a default."""
    return q.Janitor(conn("janitor"), claim_min_idle_ms=min_idle, _unsafe_floor_override_for_tests=True)


def case_sweep(admin):
    c = "sweep"
    s, dlq = fresh(admin, "sweep")
    p, eff = q.Producer(conn("producer")), Effects()
    j = tj()
    gens = [mkc(s, "g", q.consumer_name(), dlq, eff, apply_effect, min_idle_ms=300) for _ in range(5)]
    for k in gens:
        k.poll()                                     # five process starts, five registered names
    ok(c, len(names_of(admin, s)) == 5, "every restart leaves a consumer record behind: %d registered after 5 starts" % len(names_of(admin, s)))
    p.add(s, "w1", {"n": 1})
    wd = mkc(s, "g", q.consumer_name(), dlq, eff, apply_effect, min_idle_ms=300)
    wd.read_new()                                    # wd receives w1 and dies
    time.sleep(0.5)
    live = mkc(s, "g", q.consumer_name(), dlq, eff, apply_effect, min_idle_ms=5000)
    live.poll()
    r = j.sweep_consumers(s, "g", idle_ms=300)
    ok(c, sorted(r["removed"]) == sorted(k.name for k in gens), "the sweep removed the 5 dead names with nothing pending (%d removed)" % len(r["removed"]))
    ok(c, r["held"] == [wd.name] and wd.name in names_of(admin, s) and len(pending_ids(admin, s, "g")) == 1, "a dead consumer that holds a pending entry is NOT removed: its entry stays pending")
    ok(c, live.name in names_of(admin, s) and live.name not in r["removed"], "a consumer that polled a moment ago is kept")
    cl = mkc(s, "g", q.consumer_name(), dlq, eff, apply_effect, min_idle_ms=300)
    time.sleep(0.4)
    cl.poll()                                        # a live consumer claims w1 after min-idle
    r = j.sweep_consumers(s, "g", idle_ms=300)
    ok(c, eff == {"w1": 1} and wd.name in r["removed"] and cl.name not in r["removed"], "after a live consumer claimed and handled it, the emptied name is removed: nothing lost (effects %s)" % dict(eff))
    # the function itself, called directly: refuses with pending, refuses when active, deletes at zero, answers absent
    jc = conn("janitor")
    hold = mkc(s, "g", q.consumer_name(), dlq, eff, apply_effect, min_idle_ms=5000)
    p.add(s, "w1b", {"n": 1})
    hold.read_new()
    time.sleep(0.3)
    fc = lambda name, idle: jc.cmd("FCALL", "sweep_consumer", 1, s, "g", name, idle)  # noqa: E731
    ok(c, fc(hold.name, 100) == "pending" and hold.name in names_of(admin, s), "sweep_consumer refuses a consumer with pending entries ('pending')")
    ok(c, fc(cl.name, 60000) == "idle" and cl.name in names_of(admin, s), "sweep_consumer refuses a consumer idle for less than the bound ('idle')")
    ok(c, fc("nobody", 100) == "absent" and fc(cl.name, 100) == "deleted" and cl.name not in names_of(admin, s), "sweep_consumer deletes at pending 0 and idle >= bound ('deleted'), answers 'absent' for an unknown name")
    # race A: an entry is delivered AFTER the list was read, before the call; and another consumer wakes
    r1 = mkc(s, "g", q.consumer_name(), dlq, eff, apply_effect, min_idle_ms=5000)
    r2 = mkc(s, "g", q.consumer_name(), dlq, eff, apply_effect, min_idle_ms=5000)
    r1.poll()
    r2.poll()
    time.sleep(0.4)
    before_pending = len(pending_ids(admin, s, "g"))

    def before(name):
        if name == r1.name:
            p.add(s, "w2", {"n": 2})
            r1.read_new()                            # receives w2 now (r2's read is empty whichever of the two the sweep meets first)
        if name == r2.name:
            r2.read_new()                            # an empty read: it is alive again

    r = j.sweep_consumers(s, "g", idle_ms=300, _before_call=before)
    ok(c, r1.name in r["held"] and r1.name in names_of(admin, s) and len(pending_ids(admin, s, "g")) == before_pending + 1, "a consumer that received an entry after the list was read is held, not deleted: its pending record is intact")
    ok(c, r2.name in names_of(admin, s) and r2.name not in r["removed"], "a consumer that woke up after the list was read is kept")
    # race B: the OLD client-side recheck-then-delete had a window; here the delivery lands just before the call and is never lost
    r3 = mkc(s, "g", q.consumer_name(), dlq, eff, apply_effect, min_idle_ms=5000)
    r3.poll()
    time.sleep(0.4)
    w3 = p.add(s, "w3", {"n": 3})

    def between(name):
        if name == r3.name:
            r3.read_new()

    r = j.sweep_consumers(s, "g", idle_ms=300, _before_call=between)
    ok(c, r3.name in r["held"] and w3 in pending_ids(admin, s, "g") and w3 in ids(admin, s), "a delivery placed right before the delete keeps its pending record (the old client-side recheck lost it for good)")
    # control: the blind delete of a consumer with pending loses it (case deregister shows the same)
    # the floor
    plain = q.Janitor(conn("janitor"))
    try:
        plain.sweep_consumers(s, "g", idle_ms=59999)
        floor1 = False
    except ValueError:
        floor1 = True
    plain10 = q.Janitor(conn("janitor"), claim_min_idle_ms=10000)
    try:
        plain10.sweep_consumers(s, "g", idle_ms=99999)
        floor2 = False
    except ValueError:
        floor2 = True
    ok(c, floor1 and floor2, "the sweep bound has a floor: below 60 s, or below 10 x the claim min-idle, it is refused (ValueError)")
    ok(c, isinstance(plain.sweep_consumers(s, "g", idle_ms=q.SWEEP_FLOOR_MS)["removed"], list), "a bound exactly at the floor is accepted")


def case_sweep_stress(admin):
    """Deliveries against sweeps, 20 short iterations: consumers that sleep past the sweep bound then read; a sweeper
    running flat out. An entry that is delivered but loses its pending record is never handled (the owner check says
    'lost') and never redelivered: it shows as an entry never applied. A flake is a finding, never retried."""
    c = "sweepstress"
    bad, total, removed_total, t0 = [], 0, 0, time.time()
    for it in range(20):
        s, dlq = fresh(admin, "sws%d" % it)
        eff, stop, errs, rem = Effects(), threading.Event(), [], [0]
        want = {"e%d" % i for i in range(30)}

        def produce():
            pr = q.Producer(conn("producer"))
            for i in range(30):
                pr.add(s, "e%d" % i, {"n": i})
                time.sleep(0.015)

        def consume(n):
            k = mkc(s, "g", q.consumer_name(), dlq, eff, apply_effect, count=2, min_idle_ms=2000)
            while not stop.is_set():
                time.sleep(0.1 + 0.03 * n)          # idle past the 100 ms sweep bound before every read
                try:
                    k.poll()
                except Exception as e:  # noqa: BLE001
                    errs.append("consumer %s" % e)
                    return

        def sweeper():
            j = tj()
            while not stop.is_set():
                try:
                    rem[0] += len(j.sweep_consumers(s, "g", idle_ms=100)["removed"])
                except Exception as e:  # noqa: BLE001
                    errs.append("sweeper %s" % e)
                    return

        ts = [threading.Thread(target=consume, args=(n,)) for n in range(3)] + [threading.Thread(target=sweeper)]
        pt = threading.Thread(target=produce)
        [t.start() for t in ts + [pt]]
        pt.join()
        end = time.time() + 6
        while time.time() < end and set(eff) != want and not errs:
            time.sleep(0.02)
        stop.set()
        [t.join() for t in ts]
        total += len(want)
        removed_total += rem[0]
        missing = want - set(eff)
        if missing or errs:
            bad.append("iteration %d: %d delivered entries never applied (pending record lost), errors %s" % (it, len(missing), errs[:2]))
            break
    ok(c, not bad, "20 iterations (%.1f s), %d entries: no entry was delivered and then lost to a sweep%s" % (time.time() - t0, total, "" if not bad else " -- " + bad[0]))
    ok(c, removed_total > 0, "non-vacuous: the sweeps removed %d idle consumer records while deliveries were running" % removed_total)


def case_claim_pages(admin):
    c = "claimpages"
    s, dlq = fresh(admin, "pages")
    p = q.Producer(conn("producer"))
    eids = [p.add(s, "k%d" % i, {"n": i}) for i in range(1001)]
    c1 = mkc(s, "g", "c1", dlq, Effects(), apply_effect, count=2000)
    c1.read_new()
    time.sleep(2.2)
    admin.cmd("XCLAIM", s, "g", "c9", 0, *eids[:1000])   # 1000 busy again, the last one stays idle
    cnt = {"n": 0}

    class Counting:
        def __init__(self, inner):
            self.inner = inner

        def cmd(self, *a):
            if a[0] == "XAUTOCLAIM":
                cnt["n"] += 1
            return self.inner.cmd(*a)

    eff = Effects()
    c2 = q.Consumer(Counting(conn("consumer")), conn("deadletter"), s, "g", "c2", dlq, eff, apply_effect, min_idle_ms=2000, count=10, max_claim_pages=3)
    p.add(s, "fresh", {"n": -1})
    got = c2.poll()
    ok(c, cnt["n"] == 3, "one poll spends at most max_claim_pages (3) XAUTOCLAIM calls on a 1000-entry busy pending list (spent %d)" % cnt["n"])
    ok(c, [r for _, r in got] == ["acked"] and eff == {"fresh": 1}, "and a NEW entry is still delivered in that same poll: the long pending list does not monopolise the loop (%s)" % got)
    calls, found, worst = 0, [], 0
    while not found and calls < 8:
        cnt["n"] = 0
        found = c2.claim_idle()
        calls += 1
        worst = max(worst, cnt["n"])
    ok(c, [i for i, _ in found] == [eids[1000]] and worst <= 3, "the idle entry at the END of the list is found on a later cycle (call %d), every call within 3 pages (worst %d)" % (calls + 1, worst))


def case_dlq_crash(admin):
    c = "dlqcrash"
    s, dlq = fresh(admin, "dlqcrash")
    p = q.Producer(conn("producer"))
    b1, b2 = p.add(s, "bad1", {"n": 1}), p.add(s, "bad2", {"n": 2})

    def boom(eid, fields, effects):
        raise ValueError("poison")

    class AckFlaky:    # the consumer dies between the dead-letter XADD and the XACK of the original: the first XACK never lands
        def __init__(self, inner):
            self.inner, self.armed = inner, True

        def cmd(self, *a):
            if a[0] == "XACK" and self.armed:
                self.armed = False
                raise OSError("crash between the dead-letter append and the ack")
            return self.inner.cmd(*a)

    cons = q.Consumer(AckFlaky(conn("consumer")), conn("deadletter"), s, "g", "c1", dlq, Effects(), boom, max_deliveries=1, min_idle_ms=300)
    first = cons.poll()
    ok(c, sorted(r for _, r in first) == ["dead", "dead-failed"] and admin.cmd("XLEN", dlq) == 2, "the crash between the dead-letter append and the ack leaves the original pending (%s)" % [r for _, r in first])
    time.sleep(0.4)
    cons.poll()
    raw = admin.cmd("XRANGE", dlq, "-", "+")
    ok(c, len(raw) == 3 and admin.cmd("XPENDING", s, "g")[0] == 0, "it is dead-lettered again and then acked: the dead-letter stream holds a DUPLICATE (%d entries for 2 originals)" % len(raw))
    uniq = q.dead_letters(admin, dlq)
    ok(c, sorted(f["orig_id"] for _, f in uniq) == sorted([b1, b2]), "the dead-letter reader dedups by (orig_stream, group, orig_id): exactly one entry per original (%d)" % len(uniq))


def case_stress(admin):
    """The janitor's trim against concurrent producers and consumers, 20 short iterations: an entry is never trimmed
    while unacknowledged. A violation shows as a consumer meeting a trimmed-but-pending entry ('gone'), a produced
    entry never applied, or a janitor error. Stops at the first bad iteration; a flake is a finding, never retried."""
    c = "stress"
    iters, bad, trimmed, total, t0 = 20, [], 0, 0, time.time()
    for it in range(iters):
        s, dlq = fresh(admin, "stress%d" % it)
        eff, gone, errs, stop, tr = Effects(), [], [], threading.Event(), [0]
        want = set()

        def produce(t):
            p = q.Producer(conn("producer"))
            for i in range(150):
                p.add(s, "p%d-%d" % (t, i), {"n": i})

        def consume(n):
            k = mkc(s, "g", "w%d" % n, dlq, eff, apply_effect, count=5, min_idle_ms=400)
            while not stop.is_set():
                try:
                    res = k.poll()
                except Exception as e:  # noqa: BLE001
                    errs.append("consumer %s" % e)
                    return
                gone.extend(r for r in res if r[1] == "gone")
                if not res:
                    time.sleep(0.003)

        def janitor():
            j = q.Janitor(conn("janitor"))
            while not stop.is_set():
                try:
                    tr[0] += j.trim(s)
                except Exception as e:  # noqa: BLE001
                    errs.append("janitor %s" % e)
                    return

        for t in range(2):
            want |= {"p%d-%d" % (t, i) for i in range(150)}
        ps = [threading.Thread(target=produce, args=(t,)) for t in range(2)]
        cs = [threading.Thread(target=consume, args=(n,)) for n in range(3)] + [threading.Thread(target=janitor)]
        [t.start() for t in cs + ps]
        [t.join() for t in ps]
        end = time.time() + 6
        while time.time() < end and set(eff) != want and not errs:
            time.sleep(0.02)
        stop.set()
        [t.join() for t in cs]
        trimmed += tr[0]
        total += len(want)
        missing = want - set(eff)
        if gone or missing or errs:
            bad.append("iteration %d: %d trimmed-while-pending, %d never applied, errors %s" % (it, len(gone), len(missing), errs[:2]))
            break
    ok(c, not bad, "%d iterations (%.1f s), %d entries: an unacknowledged entry was never trimmed, every one applied, no janitor error%s" % (it + 1, time.time() - t0, total, "" if not bad else " -- " + bad[0]))
    ok(c, trimmed > 0, "non-vacuous: the janitor trimmed %d entries while the producers and consumers ran" % trimmed)


def case_no_group(admin):
    c = "nogroup"
    s = "q:nogroup-" + RUN
    for i in range(5):
        admin.cmd("XADD", s, "*", "idem", "x%d" % i, "n", i)   # a raw XADD (what a producer role CAN do) creates a stream with no group
    j = q.Janitor(conn("janitor"))
    ok(c, j.safe_bound(s) is None and j.trim(s) == 0 and admin.cmd("XLEN", s) == 5, "a stream with ZERO groups is never trimmed (nothing is known consumed)")
    n1, n2 = q.consumer_name(), q.consumer_name()
    ok(c, n1 != n2 and str(os.getpid()) in n1, "consumer names are unique per start (host-pid-random): %s / %s" % (n1, n2))


def case_libver(admin):
    """The server-side function library on a server that has not got it, got an older one, or loses it mid-sweep."""
    c = "libver"
    lua = open(os.environ.get("QLUA", "/w/streams/conf/functions/streamguards.lua")).read()
    v_old = lua.replace("local LIB_VERSION = %d" % q.LIB_VERSION, "local LIB_VERSION = %d" % (q.LIB_VERSION - 1))
    unversioned = "\n".join(ln for ln in lua.splitlines() if "register_function('streamguards_version'" not in ln) + "\n"
    ok(c, v_old != lua and unversioned != lua, "fixtures: an older-version and an unversioned copy of the library were derived from the shipped file")
    loads = []

    def loader():
        loads.append(1)
        q.load_library(conn("admin"), lua)

    seq = [0]

    def stream_with_idle(tag, n=2):
        seq[0] += 1
        s, dlq = fresh(admin, "%s%d" % (tag, seq[0]))
        eff = Effects()
        ks = [mkc(s, "g", q.consumer_name(), dlq, eff, apply_effect, min_idle_ms=300) for _ in range(n)]
        for k in ks:
            k.poll()
        time.sleep(0.4)
        return s, ks

    def names(s):
        return [q.pairs(r)["name"] for r in admin.cmd("XINFO", "CONSUMERS", s, "g")]

    def drop():
        try:
            admin.cmd("FUNCTION", "DELETE", q.LIB_NAME)
        except q.RespError:
            pass

    def version_on_server():
        return conn("janitor").cmd("FCALL", "streamguards_version", 0)

    # A. a server that never got the library (fresh volume, replica that missed it)
    drop()
    s, ks = stream_with_idle("lv-a")
    j = tj()
    try:
        j.sweep_consumers(s, "g", idle_ms=300)
        raised = None
    except q.LibraryError as e:
        raised = e
    ok(c, raised is not None and "absent" in str(raised) and len(names(s)) == 2, "A: no library, no loader: the sweep raises LibraryError ('absent or unversioned'), deletes nothing")
    try:
        r = tj().sweep_consumers(s, "g", idle_ms=10 ** 9)
    except q.LibraryError:
        r = "raised"
    ok(c, r == "raised", "A: even with NOTHING idle enough to sweep the missing library is reported, not read as 'nothing to do'")
    jl = q.Janitor(conn("janitor"), claim_min_idle_ms=100, _unsafe_floor_override_for_tests=True, library_loader=loader)
    r = jl.sweep_consumers(s, "g", idle_ms=300)
    ok(c, len(loads) == 1 and sorted(r["removed"]) == sorted(k.name for k in ks) and version_on_server() == q.LIB_VERSION,
       "A: with a loader the library is provisioned once, the sweep proceeds and removes %d names; the server reports version %s" % (len(r["removed"]), version_on_server()))
    jl.sweep_consumers(s, "g", idle_ms=300)
    ok(c, len(loads) == 1, "A: a second sweep finds the right version and loads nothing (idempotent)")
    # B. an older version, and one from before versioning, is replaced, never used
    for label, text in (("older version", v_old), ("unversioned library", unversioned)):
        admin.cmd("FUNCTION", "LOAD", "REPLACE", text)
        s, ks = stream_with_idle("lv-b")
        try:
            tj().sweep_consumers(s, "g", idle_ms=300)
            raised = None
        except q.LibraryError as e:
            raised = e
        ok(c, raised is not None and len(names(s)) == 2, "B: %s on the server, no loader: LibraryError, the stale library deleted nothing" % label)
        n0 = len(loads)
        r = jl.sweep_consumers(s, "g", idle_ms=300)
        ok(c, len(loads) == n0 + 1 and len(r["removed"]) == 2 and version_on_server() == q.LIB_VERSION, "B: %s replaced by the loader, then used (version %s)" % (label, version_on_server()))
    # B2. a server NEWER than this client (another client version rolled out first): never downgraded, never used
    v_new = lua.replace("local LIB_VERSION = %d" % q.LIB_VERSION, "local LIB_VERSION = %d" % (q.LIB_VERSION + 1))
    admin.cmd("FUNCTION", "LOAD", "REPLACE", v_new)
    s, ks = stream_with_idle("lv-n")
    n0 = len(loads)
    try:
        jl.sweep_consumers(s, "g", idle_ms=300)
        raised = None
    except q.LibraryError as e:
        raised = e
    ok(c, raised is not None and str(q.LIB_VERSION + 1) in str(raised) and str(q.LIB_VERSION) in str(raised) and len(loads) == n0 and version_on_server() == q.LIB_VERSION + 1 and len(names(s)) == 2,
       "B2: a newer library (version %d) on the server: LibraryError names both versions, the loader was not called, the newer library stays, nothing deleted" % (q.LIB_VERSION + 1))
    admin.cmd("FUNCTION", "LOAD", "REPLACE", lua)
    # C. the library vanishes between the version check and the call (restart without it, failover): reload once, retry once
    s, ks = stream_with_idle("lv-c", 3)
    n0, hit = len(loads), []

    def vanish(name):
        if not hit:
            hit.append(name)
            drop()
    r = jl.sweep_consumers(s, "g", idle_ms=300, _before_call=vanish)
    ok(c, hit and len(loads) == n0 + 1 and len(r["removed"]) == 3, "C: the library deleted mid-sweep: one reload, the call retried, all 3 names removed (%d loads)" % (len(loads) - n0))
    # D. a failing load is loud, and does not damage what is there
    try:
        admin.cmd("FUNCTION", "LOAD", "REPLACE", "#!lua name=streamguards\nredis.register_function('x', function(")
        broke = False
    except q.RespError:
        broke = True
    ok(c, broke and version_on_server() == q.LIB_VERSION, "D: a library that fails to compile is refused by the server and the working one stays (atomic replace)")

    def bad_loader():
        q.load_library(conn("admin"), "#!lua name=streamguards\nredis.register_function('x', function(")
    drop()
    s, ks = stream_with_idle("lv-d")
    jb = q.Janitor(conn("janitor"), claim_min_idle_ms=100, _unsafe_floor_override_for_tests=True, library_loader=bad_loader)
    try:
        jb.sweep_consumers(s, "g", idle_ms=300)
        raised = None
    except q.RespError as e:
        raised = e
    ok(c, raised is not None and len(names(s)) == 2, "D: the loader's failure surfaces from the sweep (%s), nothing deleted" % (str(raised)[:50],))
    # E. N loaders at once, while a sweeper keeps calling: no error, one library, the right version
    drop()
    loader()
    errs, stop, calls = [], threading.Event(), [0]

    def sweeper():
        jc = conn("janitor")
        while not stop.is_set():
            try:
                jc.cmd("FCALL", "sweep_consumer", 1, "q:none-%s" % RUN, "g", "x", 100)
            except q.RespError as e:
                if "Function not found" in str(e):
                    errs.append(str(e))
            calls[0] += 1

    def loadn():
        try:
            a = conn("admin")
            for _ in range(8):
                q.load_library(a, lua)
        except Exception as e:  # noqa: BLE001
            errs.append("loader: %s" % e)
    th = threading.Thread(target=sweeper)
    th.start()
    ws = [threading.Thread(target=loadn) for _ in range(16)]
    for w in ws:
        w.start()
    for w in ws:
        w.join()
    stop.set()
    th.join()
    libs = [x for x in admin.cmd("FUNCTION", "LIST", "LIBRARYNAME", q.LIB_NAME)]
    ok(c, not errs and len(libs) == 1 and version_on_server() == q.LIB_VERSION,
       "E: 16 parallel loaders (8 loads each) replace the library with no error; a sweeper that called %d times never met 'Function not found'; one library, version %s" % (calls[0], version_on_server()))
    loader()


def sweep_metrics_run(admin):
    """A real failing sweep (the library deleted on the server), then a real good one; returns the SweepMetrics after each."""
    lua = open(os.environ.get("QLUA", "/w/streams/conf/functions/streamguards.lua")).read()
    s, dlq = fresh(admin, "swm%s" % uuid.uuid4().hex[:4])
    eff = Effects()
    k = mkc(s, "g", q.consumer_name(), dlq, eff, apply_effect, min_idle_ms=300)
    k.poll()
    time.sleep(0.4)
    m = q.SweepMetrics()
    j = q.Janitor(conn("janitor"), claim_min_idle_ms=100, _unsafe_floor_override_for_tests=True, metrics=m)
    q.load_library(conn("admin"), lua)
    j.sweep_consumers(s, "g", idle_ms=300)
    t_ok = m.last_success
    time.sleep(0.05)
    admin.cmd("FUNCTION", "DELETE", q.LIB_NAME)
    try:
        j.sweep_consumers(s, "g", idle_ms=300)
        raised = False
    except q.LibraryError:
        raised = True
    after_fail = (m.last_success, m.failures, raised, m.render())
    q.load_library(conn("admin"), lua)
    time.sleep(0.05)
    j.sweep_consumers(s, "g", idle_ms=300)
    return t_ok, after_fail, (m.last_success, m.failures, m.render())


def case_sweepmetrics(admin):
    c = "sweepmetrics"
    t_ok, (t_f, n_f, raised, text_f), (t_2, n_2, text_2) = sweep_metrics_run(admin)
    ok(c, raised and n_f == 1 and t_f == t_ok, "a sweep that cannot run (library deleted on the server) counts 1 failure and leaves the last-success timestamp where it was")
    ok(c, "streams_janitor_sweep_failures_total 1\n" in text_f and "streams_janitor_sweep_last_success_timestamp_seconds %.3f\n" % t_ok in text_f, "the exposition text shows both series after the failure")
    ok(c, t_2 > t_ok and n_2 == 1, "the next sweep that completes moves the last-success timestamp forward (+%.2fs) and the failure count stays 1" % (t_2 - t_ok))


CASES = [("happy", case_happy), ("crash", case_crash_redelivery), ("disjoint", case_two_consumers_disjoint), ("poison", case_poison),
         ("trim", case_trim), ("acl", case_acl), ("dedup", case_dedup), ("deregister", case_deregister), ("ackorder", case_ack_after_effect), ("oom", case_oom), ("ownerlost", case_owner_lost), ("claimcursor", case_claim_cursor), ("crashloop", case_crash_loop_cap), ("dlqfail", case_dlq_append_fails), ("nogroup", case_no_group),
         ("sweep", case_sweep), ("sweepstress", case_sweep_stress), ("claimpages", case_claim_pages), ("dlqcrash", case_dlq_crash), ("stress", case_stress), ("libver", case_libver), ("sweepmetrics", case_sweepmetrics)]


def main():
    args = sys.argv[2:]
    if args[:1] == ["seed"]:
        a = conn("admin")
        try:
            a.cmd("XGROUP", "CREATE", args[1], "g", "$", "MKSTREAM")
        except q.RespError:
            pass
        p = q.Producer(conn("producer"))
        for i in range(int(args[2])):
            p.add(args[1], "s%d" % i, {"n": i})
        print("seeded %s" % args[2])
        return 0
    if args[:1] == ["scrape-seed"]:   # a stream, a group, one consumer with a pending entry, one dead letter: every series the exporter must show
        a = conn("admin")
        a.cmd("XGROUP", "CREATE", "q:jobs", "g", "$", "MKSTREAM")
        p = q.Producer(conn("producer"))
        for i in range(3):
            p.add("q:jobs", "m%d" % i, {"n": i})
        cons = conn("consumer")
        cons.cmd("XREADGROUP", "GROUP", "g", "c1", "COUNT", 2, "STREAMS", "q:jobs", ">")
        conn("deadletter").cmd("XADD", "dlq:jobs", "*", "orig_id", "0-1", "reason", "seed")
        print("seeded scrape fixtures")
        return 0
    if args[:1] == ["metrics-sample"]:   # the sweep's own exposition text after a real failure and a real success, for promtool check metrics
        print(sweep_metrics_run(conn("admin"))[2][2], end="")
        return 0
    if args[:1] == ["count"]:
        print(conn("admin").cmd("XLEN", args[1]))
        return 0
    only = None
    if args[:1] == ["--only"]:
        only = set(args[1].split(","))
    admin = conn("admin")
    for name, fn in CASES:
        if only is None or name in only:
            try:
                fn(admin)
            except Exception as e:  # a crashed case is a failed case, never a silent skip
                global failed
                failed += 1
                print("FAIL %s: case raised %s: %s" % (name, type(e).__name__, e))
            finally:
                if name in ("libver", "sweepmetrics"):   # these cases delete and replace the library: leave the server as the lane provisioned it
                    q.load_library(admin, open(os.environ.get("QLUA", "/w/streams/conf/functions/streamguards.lua")).read())
    print("live-cases: PASS %d FAIL %d" % (passed, failed))
    return 0 if failed == 0 and passed > 0 else 1


sys.exit(main())
