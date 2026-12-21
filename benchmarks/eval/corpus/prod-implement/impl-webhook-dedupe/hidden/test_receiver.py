import threading
import unittest

from hooks.receiver import Receiver


class Gate:
    """an apply() whose calls park until released; records every call."""

    def __init__(self, fail_first=False):
        self.release = threading.Event()
        self.entered = threading.Event()
        self.calls = []
        self.fail_first = fail_first
        self._lock = threading.Lock()

    def __call__(self, ev):
        with self._lock:
            self.calls.append(ev["id"])
            n = len(self.calls)
        self.entered.set()
        self.release.wait(5)
        if self.fail_first and n == 1:
            raise RuntimeError("downstream failed")


def spawn(r, ev, results, key):
    def go():
        try:
            results[key] = r.handle(ev)
        except Exception as e:  # noqa: BLE001
            results[key] = e
    t = threading.Thread(target=go, daemon=True)
    t.start()
    return t


class Sequential(unittest.TestCase):
    def test_apply_once_then_duplicate(self):
        got = []
        r = Receiver(got.append)
        self.assertEqual(r.handle({"id": "a", "type": "t"}), "applied")
        self.assertEqual(r.handle({"id": "a", "type": "t"}), "duplicate")
        self.assertEqual(r.handle({"id": "b", "type": "t"}), "applied")
        self.assertEqual([e["id"] for e in got], ["a", "b"])

    def test_missing_or_non_string_id_is_a_value_error_and_calls_nothing(self):
        got = []
        r = Receiver(got.append)
        for ev in ({"type": "t"}, {"id": 7, "type": "t"}, {"id": None}, {"id": ["a"]}):
            with self.assertRaises(ValueError):
                r.handle(ev)
        self.assertEqual(got, [])

    def test_exception_propagates_and_id_stays_unapplied(self):
        calls = []

        def apply(ev):
            calls.append(1)
            if len(calls) == 1:
                raise RuntimeError("boom")
        r = Receiver(apply)
        with self.assertRaises(RuntimeError):
            r.handle({"id": "x"})
        self.assertEqual(r.handle({"id": "x"}), "applied")
        self.assertEqual(r.handle({"id": "x"}), "duplicate")
        self.assertEqual(len(calls), 2)


class Concurrent(unittest.TestCase):
    def test_same_id_in_flight_applies_once(self):
        g = Gate()
        r = Receiver(g)
        res = {}
        ts = [spawn(r, {"id": "dup"}, res, 0)]
        self.assertTrue(g.entered.wait(5))
        ts += [spawn(r, {"id": "dup"}, res, i) for i in (1, 2, 3)]
        threading.Event().wait(0.3)
        g.release.set()
        for t in ts:
            t.join(5)
            self.assertFalse(t.is_alive())
        self.assertEqual(g.calls, ["dup"])
        self.assertEqual(sorted(res.values()), ["applied", "duplicate", "duplicate", "duplicate"])

    def test_waiter_gets_its_chance_when_the_first_attempt_fails(self):
        g = Gate(fail_first=True)
        r = Receiver(g)
        res = {}
        t1 = spawn(r, {"id": "f"}, res, "first")
        self.assertTrue(g.entered.wait(5))
        t2 = spawn(r, {"id": "f"}, res, "second")
        threading.Event().wait(0.3)
        g.release.set()
        t1.join(5); t2.join(5)
        self.assertFalse(t1.is_alive() or t2.is_alive())
        self.assertIsInstance(res["first"], RuntimeError)
        self.assertEqual(res["second"], "applied")
        self.assertEqual(len(g.calls), 2)
        self.assertEqual(r.handle({"id": "f"}), "duplicate")

    def test_other_ids_are_not_blocked_by_a_slow_apply(self):
        slow = threading.Event()
        started = threading.Event()
        done = []

        def apply(ev):
            if ev["id"] == "slow":
                started.set()
                slow.wait(5)
            done.append(ev["id"])
        r = Receiver(apply)
        res = {}
        ts = spawn(r, {"id": "slow"}, res, "s")
        self.assertTrue(started.wait(5))
        tf = spawn(r, {"id": "fast"}, res, "f")
        tf.join(2)
        finished = not tf.is_alive()
        slow.set()
        ts.join(5)
        self.assertTrue(finished, "a delivery of another id waited for a slow apply")
        self.assertEqual(res["f"], "applied")
        self.assertEqual(done, ["fast", "slow"])


if __name__ == "__main__":
    unittest.main()
