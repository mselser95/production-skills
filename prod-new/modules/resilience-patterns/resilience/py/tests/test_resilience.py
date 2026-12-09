import queue
import threading
import unittest

from resilience import (RealClock, StoreFull, Breaker, Bulkhead, BulkheadFull, CircuitOpen, Deadline, DeadlineExceeded, FakeClock, IdempotencyStore, KeyInUse,
                        KeyReuse, Request, RetryBudget, RetryBudgetExhausted, RetryPolicy, Shed, Shedder, backoff, breaker_call,
                        bulkhead_call, hedge, new_key, retry, CLOSED, OPEN)
from resilience import metrics


class Boom(Exception):
    pass


class FakeDown:
    """The scripted downstream: answers from a list, counts calls, never touches a network."""

    def __init__(self, errs=()):
        self.errs, self.calls = list(errs), 0

    def __call__(self, dl):
        i = self.calls
        self.calls += 1
        if i < len(self.errs) and self.errs[i] is not None:
            raise self.errs[i]
        return i


def always(n):
    return [Boom()] * n


def policy(r=0.5, **kw):
    d = dict(max_attempts=5, base=0.1, cap=2.0, per_try=1.0, rand=lambda: r)
    d.update(kw)
    return RetryPolicy(**d)


def dl_for(clk, s=60.0):
    return Deadline.after(clk.now(), s)


class Rec:
    def __init__(self):
        self.c = {}

    def inc(self, name, label=""):
        self.c[name + "/" + label] = self.c.get(name + "/" + label, 0) + 1

    def set(self, name, label, v):
        pass


class T(unittest.TestCase):
    def test_backoff_within_bounds(self):
        p = policy()
        for attempt in range(80):
            ceil = min(p.cap, p.base * 2 ** attempt)
            for r in (0, 0.25, 0.5, 0.999999):
                d = backoff(p, attempt, r)
                self.assertTrue(0 <= d < ceil or (r == 0 and d == 0), (attempt, r, d))

    def test_backoff_is_jittered(self):
        p = policy()
        self.assertEqual(len({backoff(p, 3, r) for r in (0.1, 0.3, 0.5, 0.7, 0.9)}), 5)
        self.assertEqual(backoff(p, 3, 0), 0)

    def test_retry_sleeps_the_jittered_backoff(self):
        clk, f = FakeClock(), FakeDown(always(2))
        retry(clk, policy(0.5), Request(idempotent=True), dl_for(clk), f)
        self.assertEqual(f.calls, 3)
        self.assertEqual(clk.slept, [0.05, 0.1])

    def test_retry_budget_caps_retries(self):
        clk, f = FakeClock(), FakeDown(always(100000))
        budget = RetryBudget(0.1, 10)
        n = 1000
        for _ in range(n):
            try:
                retry(clk, policy(0, max_attempts=4, base=0.001, cap=0.001, budget=budget), Request(idempotent=True), dl_for(clk, 3600), f)
            except Exception:
                pass
        retries = f.calls - n
        self.assertLessEqual(retries, n // 10)
        self.assertGreaterEqual(retries, n // 10 - 1)

    def test_retry_budget_exhausted_is_reported(self):
        clk, f = FakeClock(), FakeDown(always(10))
        with self.assertRaises(RetryBudgetExhausted) as cm:
            retry(clk, policy(0, budget=RetryBudget(0.1, 10)), Request(idempotent=True), dl_for(clk), f)
        self.assertIsInstance(cm.exception.__cause__, Boom)
        self.assertEqual(f.calls, 1)

    def test_non_idempotent_never_retried(self):
        clk, f = FakeClock(), FakeDown(always(10))
        with self.assertRaises(Boom):
            retry(clk, policy(), Request(), dl_for(clk), f)
        self.assertEqual((f.calls, clk.slept), (1, []))

    def test_keyed_write_retried_with_one_key_executes_once(self):
        clk = FakeClock()
        store, executed, keys, lose = IdempotencyStore(clk, 3600), [0], [], [2]
        key = new_key(lambda: bytes([1, 2, 3]) + bytes(13))

        def call(dl):
            keys.append(key)

            def commit():
                executed[0] += 1
                return 42
            v = store.do(key, "POST /pay 10", commit)
            if lose[0] > 0:  # the write committed, the response was lost
                lose[0] -= 1
                raise Boom()
            return v
        v = retry(clk, policy(), Request(idempotency_key=key), dl_for(clk), call)
        self.assertEqual((v, len(keys), executed[0]), (42, 3, 1))
        self.assertEqual(set(keys), {key})

    def test_idempotency_store_rules(self):
        clk = FakeClock()
        s = IdempotencyStore(clk, 60)
        ran = []
        self.assertEqual(s.do("k", "a", lambda: (ran.append(1), 11)[1]), 11)
        self.assertEqual(s.do("k", "a", lambda: (ran.append(1), 22)[1]), 11)  # a duplicate returns the stored outcome
        self.assertEqual(len(ran), 1)  # and does not run again
        with self.assertRaises(KeyReuse):
            s.do("k", "b", lambda: 2)
        inner = []

        def outer():
            try:
                s.do("j", "a", lambda: 9)
            except KeyInUse as e:
                inner.append(e)
            return 1
        s.do("j", "a", outer)
        self.assertEqual(len(inner), 1)
        clk.advance(120)
        s.do("k", "a", lambda: ran.append(1))
        self.assertEqual(len(ran), 2)

    def test_retry_does_not_retry_own_refusals(self):
        for e in (CircuitOpen(), BulkheadFull(), Shed()):
            clk, f = FakeClock(), FakeDown([e, e, e])
            with self.assertRaises(type(e)):
                retry(clk, policy(), Request(idempotent=True), dl_for(clk), f)
            self.assertEqual(f.calls, 1)

    def test_deadline_child_never_exceeds_parent(self):
        parent = Deadline.after(1000.0, 0.3)
        for want in (0, 0.01, 0.3, 3600):
            self.assertLessEqual(parent.child(1000.0, want).at, parent.at)
        with self.assertRaises(DeadlineExceeded):
            parent.child(1000.3, 1.0)

    def test_deadline_shrinks_across_retries(self):
        clk = FakeClock()
        budgets = []

        def call(d):
            budgets.append(d.remaining(clk.now()))
            clk.advance(0.15)
            raise Boom()
        with self.assertRaises(Exception):
            retry(clk, policy(0, per_try=1.0), Request(idempotent=True), Deadline.after(clk.now(), 0.4), call)
        rem = 0.4
        for b in budgets:
            self.assertLessEqual(b, rem + 1e-9)
            rem -= 0.15
        self.assertLessEqual(len(budgets), 3)

    def test_deadline_header_round_trip_never_extends(self):
        d = Deadline.after(5000.0, 1.234567)
        self.assertLessEqual(Deadline.from_timeout_header(5000.0, d.timeout_header(5000.0), 3600).at, d.at)
        for bad in ("", "x", "-5", None):
            self.assertLessEqual(Deadline.from_timeout_header(5000.0, bad, 3600).remaining(5000.0), 0)

    def test_breaker_opens_after_threshold(self):
        clk, f = FakeClock(), FakeDown(always(10))
        b = Breaker(clk, 3, 10.0)
        for _ in range(2):
            with self.assertRaises(Boom):
                breaker_call(b, dl_for(clk), f)
        self.assertEqual(b.state, CLOSED)
        with self.assertRaises(Boom):
            breaker_call(b, dl_for(clk), f)
        self.assertEqual(b.state, OPEN)

    def test_breaker_success_resets_the_count(self):
        clk, f = FakeClock(), FakeDown([Boom(), Boom(), None, Boom(), Boom()])
        b = Breaker(clk, 3, 1.0)
        for _ in range(5):
            try:
                breaker_call(b, dl_for(clk), f)
            except Boom:
                pass
        self.assertEqual(b.state, CLOSED)

    def test_breaker_refuses_fast_while_open(self):
        clk, f = FakeClock(), FakeDown(always(10))
        b = Breaker(clk, 1, 10.0)
        with self.assertRaises(Boom):
            breaker_call(b, dl_for(clk), f)
        clk.advance(9)
        with self.assertRaises(CircuitOpen):
            breaker_call(b, dl_for(clk), f)
        self.assertEqual(f.calls, 1)

    def test_breaker_half_opens_then_closes(self):
        clk, f = FakeClock(), FakeDown([Boom()])
        b = Breaker(clk, 1, 10.0)
        with self.assertRaises(Boom):
            breaker_call(b, dl_for(clk), f)
        clk.advance(10)
        breaker_call(b, dl_for(clk), f)
        self.assertEqual(b.state, CLOSED)

    def test_breaker_failed_probe_reopens_for_a_full_cooldown(self):
        clk, f = FakeClock(), FakeDown(always(3))
        b = Breaker(clk, 1, 10.0)
        with self.assertRaises(Boom):
            breaker_call(b, dl_for(clk), f)
        clk.advance(10)
        with self.assertRaises(Boom):
            breaker_call(b, dl_for(clk), f)
        clk.advance(9)
        with self.assertRaises(CircuitOpen):
            breaker_call(b, dl_for(clk), f)

    def test_breaker_admits_one_probe_only(self):
        clk = FakeClock()
        b = Breaker(clk, 1, 1.0)
        b.record(False)
        clk.advance(1)
        self.assertEqual((b.allow(), b.allow()), (True, False))

    def test_bulkhead_never_exceeds_max(self):
        clk, mx, callers = FakeClock(), 3, 12
        b = Bulkhead(clk, mx, callers)
        lock, state, gate, events = threading.Lock(), {"in": 0, "peak": 0}, threading.Event(), queue.Queue()

        def work(dl):
            with lock:
                state["in"] += 1
                state["peak"] = max(state["peak"], state["in"])
            events.put("in")
            gate.wait()
            with lock:
                state["in"] -= 1
        self.addCleanup(gate.set)
        ts = [threading.Thread(target=bulkhead_call, args=(b, dl_for(clk, 3600), work), daemon=True) for _ in range(callers)]
        for t in ts:
            t.start()
        for _ in range(mx):
            self.assertEqual(events.get(), "in")

        def park():
            clk.wait_timers(callers - mx)
            events.put("parked")
        threading.Thread(target=park, daemon=True).start()
        # every other caller is parked on its deadline timer: from here a (max+1)th entry is a bug, not a slow start
        self.assertEqual(events.get(), "parked", "a caller beyond the limit got in")
        gate.set()
        for t in ts:
            t.join()
        self.assertEqual(state["peak"], mx)

    def test_bulkhead_refuses_when_full_and_no_queue(self):
        clk, b = FakeClock(), Bulkhead(FakeClock(), 1, 0)
        hold, entered = threading.Event(), threading.Event()

        def work(dl):
            entered.set()
            hold.wait()
        t = threading.Thread(target=bulkhead_call, args=(b, dl_for(clk), work), daemon=True)
        t.start()
        entered.wait()
        f = FakeDown()
        with self.assertRaises(BulkheadFull):
            bulkhead_call(b, dl_for(clk), f)
        self.assertEqual(f.calls, 0)
        hold.set()
        t.join()

    def test_bulkhead_queues_then_admits_and_bounds_the_queue(self):
        clk = FakeClock()
        b = Bulkhead(clk, 1, 1)
        hold, entered = threading.Event(), threading.Event()
        t = threading.Thread(target=bulkhead_call, args=(b, dl_for(clk, 3600), lambda dl: (entered.set(), hold.wait())), daemon=True)
        t.start()
        entered.wait()
        f, out = FakeDown(), []
        q = threading.Thread(target=lambda: out.append(bulkhead_call(b, dl_for(clk, 3600), f)), daemon=True)
        q.start()
        clk.wait_timers(1)
        with self.assertRaises(BulkheadFull):
            bulkhead_call(b, dl_for(clk, 3600), FakeDown())
        hold.set()
        q.join()
        t.join()
        self.assertEqual((out, f.calls), ([0], 1))

    def test_bulkhead_queue_wait_ends_at_deadline(self):
        clk = FakeClock()
        b = Bulkhead(clk, 1, 1)
        hold, entered, res = threading.Event(), threading.Event(), []
        t = threading.Thread(target=bulkhead_call, args=(b, dl_for(clk, 3600), lambda dl: (entered.set(), hold.wait())), daemon=True)
        t.start()
        entered.wait()

        def waiter():
            try:
                bulkhead_call(b, Deadline.after(clk.now(), 0.05), FakeDown())
            except DeadlineExceeded as e:
                res.append(e)
        w = threading.Thread(target=waiter, daemon=True)
        w.start()
        clk.wait_timers(1)
        clk.advance(0.05)
        w.join()
        self.assertEqual(len(res), 1)
        hold.set()
        t.join()

    def test_shed_overload(self):
        clk, s = FakeClock(), Shedder(2)
        r1 = s.admit(clk.now(), dl_for(clk))
        s.admit(clk.now(), dl_for(clk))
        with self.assertRaises(Shed):
            s.admit(clk.now(), dl_for(clk))
        r1()
        s.admit(clk.now(), dl_for(clk))

    def test_shed_deadline_that_cannot_be_met(self):
        clk, s = FakeClock(), Shedder(100, 0.02)
        with self.assertRaises(Shed):
            s.admit(clk.now(), Deadline.after(clk.now(), 0.005))
        s.admit(clk.now(), Deadline.after(clk.now(), 0.05))

    def test_hedge_only_for_idempotent_requests(self):
        for req in (Request(), Request(idempotency_key="k")):
            clk, n, entered, release = FakeClock(), [], threading.Event(), threading.Event()

            def call(dl, c):
                n.append(1)
                entered.set()
                release.wait()
            t = threading.Thread(target=hedge, args=(clk, req, dl_for(clk), 0.001, call), daemon=True)
            t.start()
            self.addCleanup(release.set)
            entered.wait()
            self.assertEqual(clk.pending(), 0, "a hedge timer exists for a request that is not idempotent")
            release.set()
            t.join()
            self.assertEqual(len(n), 1, req)

    def test_hedge_fires_after_delay_and_cancels_loser(self):
        clk, calls, lock = FakeClock(), [0], threading.Lock()
        loser_cancelled, primary_in, primary_cancel = threading.Event(), threading.Event(), []

        def call(dl, cancelled):
            with lock:
                calls[0] += 1
                mine = calls[0]
            if mine == 1:  # the primary hangs until cancelled
                primary_cancel.append(cancelled)
                primary_in.set()
                cancelled.wait()
                loser_cancelled.set()
                raise Boom()
            return 7
        res = []
        t = threading.Thread(target=lambda: res.append(hedge(clk, Request(idempotent=True), dl_for(clk), 0.08, call)), daemon=True)
        t.start()
        clk.wait_timers(1)
        primary_in.wait()
        self.assertEqual(calls[0], 1)  # nothing fired before the delay
        clk.advance(0.08)
        t.join()
        self.assertEqual(res, [7])
        self.assertTrue(primary_cancel[0].is_set(), "hedge returned without cancelling the loser")  # set before return, no waiting
        self.assertTrue(loser_cancelled.wait(5))

    def test_hedge_not_launched_when_primary_answers_first(self):
        clk, f = FakeClock(), FakeDown()
        v = hedge(clk, Request(idempotent=True), dl_for(clk), 1.0, lambda dl, c: f(dl))
        self.assertEqual((v, f.calls), (0, 1))

    def test_hedge_respects_its_budget(self):
        clk, n, lock, o = FakeClock(), [0], threading.Lock(), Rec()
        entered, release = threading.Event(), threading.Event()

        def call(dl, cancelled):
            with lock:
                n[0] += 1
                first = n[0] == 1
            if first:
                entered.set()
                release.wait()
            raise Boom()
        t = threading.Thread(target=lambda: self._swallow(hedge, clk, Request(idempotent=True), dl_for(clk), 0.001, call, RetryBudget(0, 1), o), daemon=True)
        t.start()
        self.addCleanup(release.set)
        entered.wait()
        clk.wait_timers(1)
        clk.advance(0.001)  # the delay elapses while the primary is still out: the hedge asks its (empty) budget
        release.set()
        t.join()
        self.assertEqual((n[0], o.c.get(metrics.HEDGES + "/", 0)), (1, 0))

    @staticmethod
    def _swallow(fn, *a):
        try:
            fn(*a)
        except Exception:
            pass

    def test_retry_budget_concurrent_withdraw_never_overdraws(self):
        import sys
        k, workers = 100, 16
        b = RetryBudget(1, k)
        for _ in range(k):
            b.deposit()
        won, lock = [0], threading.Lock()
        old = sys.getswitchinterval()
        sys.setswitchinterval(1e-6)  # switch threads between the check and the decrement as often as the interpreter allows
        self.addCleanup(sys.setswitchinterval, old)

        def hammer():
            n = 0
            for _ in range(2000):
                if b.withdraw():
                    n += 1
            with lock:
                won[0] += n
        ts = [threading.Thread(target=hammer, daemon=True) for _ in range(workers)]
        for t in ts:
            t.start()
        for t in ts:
            t.join()
        self.assertEqual(won[0], k)

    def test_retry_budget_withdraw_interleaved_at_the_check_never_overdraws(self):
        class Interleaved(RetryBudget):
            """Parks the first two readers of `tokens` at a barrier, so both see the same balance before either spends it: with the lock the
            second reader cannot get in (the barrier times out, a bounded real wait); without it both withdraw."""
            def __init__(self):
                self._t, self._reads = 0.0, 99
                self._barrier = threading.Barrier(2, timeout=0.3)
                super().__init__(1, 10)

            @property
            def tokens(self):
                v = self._t
                if self._reads < 2:
                    self._reads += 1
                    try:
                        self._barrier.wait()
                    except threading.BrokenBarrierError:
                        pass
                return v

            @tokens.setter
            def tokens(self, v):
                self._t = v
        b = Interleaved()
        b.tokens = 1.0
        b._reads = 0
        won, lock = [0], threading.Lock()

        def one():
            if b.withdraw():
                with lock:
                    won[0] += 1
        ts = [threading.Thread(target=one, daemon=True) for _ in range(2)]
        for x in ts:
            x.start()
        for x in ts:
            x.join()
        self.assertEqual(won[0], 1, "one token was spent twice")

    def test_idempotency_store_evicts_expired_on_insert(self):
        clk = FakeClock()
        s = IdempotencyStore(clk, 10)
        most = 0
        for i in range(10000):
            s.do("key-%d" % i, "fp", lambda: i)
            most = max(most, len(s))
            clk.advance(1)  # one key per second, each lives 10 s: at most 11 are live
        self.assertLessEqual(most, 11)
        clk.advance(3600)
        s.do("last", "fp", lambda: 0)
        self.assertEqual(len(s), 1)

    def test_idempotency_store_cap_refuses_new_keys_not_live_ones(self):
        clk = FakeClock()
        s = IdempotencyStore(clk, 60, max_entries=3)
        for i in range(3):
            s.do("k%d" % i, "fp", lambda: i)
        with self.assertRaises(StoreFull):
            s.do("new", "fp", lambda: 9)
        ran = []
        self.assertEqual(s.do("k0", "fp", lambda: ran.append(1)), 0)  # a live key survives the cap and does not run again
        self.assertEqual(ran, [])
        clk.advance(120)
        s.do("new", "fp", lambda: 9)

    def test_bulkhead_timers_stopped_when_admitted_early(self):
        base = set(threading.enumerate())
        clk = FakeClock()
        b = Bulkhead(clk, 1, 1)
        for _ in range(1000):
            hold, entered = threading.Event(), threading.Event()
            h = threading.Thread(target=bulkhead_call, args=(b, dl_for(clk, 3600), lambda dl: (entered.set(), hold.wait())), daemon=True)
            h.start()
            entered.wait()
            w = threading.Thread(target=bulkhead_call, args=(b, dl_for(clk, 3600), FakeDown()), daemon=True)
            w.start()
            clk.wait_timers(1)  # the waiter is parked on its deadline timer
            hold.set()
            h.join()
            w.join()  # admitted early
        self.assertEqual(clk.pending(), 0, "deadline timers outlived the waits that admitted early")
        # the real clock: a timer that is cancelled must give its thread back
        real = RealClock()
        handles = [real.after(3600) for _ in range(1000)]
        for x in handles:
            x.cancel()
        self.assertTrue(all(x.timer.finished.is_set() for x in handles), "a cancelled timer is still armed")
        for x in handles:
            x.timer.join()
        self.assertEqual(set(threading.enumerate()) - base, set())

    def test_hedge_timers_and_goroutines_do_not_leak(self):
        base = set(threading.enumerate())
        clk = FakeClock()
        for _ in range(1000):
            hedge(clk, Request(idempotent=True), dl_for(clk, 3600), 1.0, lambda dl, c: 1)
        self.assertEqual(clk.pending(), 0, "hedge timers outlived the calls that completed early")
        for t in set(threading.enumerate()) - base:
            t.join(5)  # the attempt threads end by themselves: wait for them, do not sleep
        self.assertEqual(set(threading.enumerate()) - base, set())

    def test_deadline_header_is_clamped(self):
        self.assertEqual(Deadline.from_timeout_header(5000.0, str(10 * 3600 * 1000), 30).remaining(5000.0), 30)
        self.assertEqual(Deadline.from_timeout_header(5000.0, "9" * 30, 30).remaining(5000.0), 30)
        self.assertEqual(Deadline.from_timeout_header(5000.0, "5000", 30).remaining(5000.0), 5.0)
        self.assertLessEqual(Deadline.from_timeout_header(5000.0, "5000", 0).remaining(5000.0), 0)

    def test_idempotency_store_panicking_fn_leaves_the_key_finished(self):
        from resilience import Abandoned
        clk = FakeClock()
        s = IdempotencyStore(clk, 60)
        for exc in (SystemExit, KeyboardInterrupt, Boom):
            key = "k-" + exc.__name__
            with self.assertRaises(exc):
                s.do(key, "fp", lambda: (_ for _ in ()).throw(exc()))
            ran = []
            with self.assertRaises((Abandoned, Boom)):  # a BaseException is recorded as Abandoned, an Exception as itself
                s.do(key, "fp", lambda: ran.append(1))
            self.assertEqual(ran, [], "a finished key must not run again")
        clk.advance(120)
        s.do("other", "fp", lambda: 1)
        self.assertEqual(len(s), 1, "the abandoned keys must expire")

    def test_idempotency_store_hung_fn_keeps_its_key_until_it_finishes(self):
        from resilience import Abandoned
        clk, o = FakeClock(), Rec()
        s = IdempotencyStore(clk, 60, max_entries=1, max_in_flight=10, obs=o)
        entered, release, out, calls, lock = threading.Event(), threading.Event(), [], [0], threading.Lock()

        def first():
            with lock:
                calls[0] += 1
            entered.set()
            release.wait()
            return 7

        def again():
            with lock:
                calls[0] += 1
            return 0
        t = threading.Thread(target=lambda: out.append(s.do("k", "fp", first)), daemon=True)
        self.addCleanup(release.set)
        t.start()
        entered.wait()
        with self.assertRaises(KeyInUse):
            s.do("k", "fp", again)
        clk.advance(11)
        with self.assertRaises(Abandoned):
            s.do("k", "fp", again)
        self.assertEqual(s.abandoned_running(), 1)
        clk.advance(300)  # far past the ttl while fn is STILL running: the key must not be evicted
        with self.assertRaises(Abandoned):
            s.do("k", "fp", again)
        self.assertEqual(calls[0], 1, "a running key was reused: a second concurrent write")
        with self.assertRaises(StoreFull):
            s.do("other", "fp", again)
        release.set()
        t.join()
        self.assertEqual((out, s.abandoned_running()), ([7], 0))
        self.assertEqual(s.do("k", "fp", again), 7)  # the real outcome, ttl not over
        self.assertEqual(calls[0], 1)
        clk.advance(120)  # ttl counted from finish
        s.do("k", "fp", again)
        self.assertEqual(calls[0], 2)

    def test_deadline_header_strict_shared_vectors(self):
        import json
        import os
        with open(os.path.join(os.path.dirname(__file__), "..", "..", "vectors", "timeout_header.json"), encoding="utf-8") as f:
            v = json.load(f)
        self.assertGreaterEqual(len(v["cases"]), 20)
        for c in v["cases"]:
            h = c["h"] * c.get("rep", 1)
            got = Deadline.from_timeout_header(5000.0, h, v["max_ms"] / 1000.0).remaining(5000.0)
            self.assertAlmostEqual(got, c["ms"] / 1000.0, places=6, msg="header %r" % h[:24])

    def test_metrics_emitted(self):
        o, clk = Rec(), FakeClock()
        retry(clk, policy(0.5, obs=o, dependency="d"), Request(idempotent=True), dl_for(clk), FakeDown(always(1)))
        with self.assertRaises(Shed):
            Shedder(0, obs=o).admit(clk.now(), dl_for(clk))
        self.assertEqual((o.c[metrics.CALLS + "/d"], o.c[metrics.RETRIES + "/d"], o.c[metrics.SHED + "/overload"]), (1, 1, 1))


if __name__ == "__main__":
    unittest.main()
