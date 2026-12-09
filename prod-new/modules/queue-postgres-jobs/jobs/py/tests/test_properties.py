"""Hermetic properties of the pure logic (standard library only). Run: python3 -B jobs/py/tests/test_properties.py
The same names are in go/core/properties_test.go; jobs/properties.tsv is the list the module check compares."""
import json
import os
import sys
import unittest

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
from pgjobs import backoff, lease, state   # noqa: E402

VEC = os.path.join(HERE, "..", "..", "vectors")
SAMPLES = (0, 1, 499_999, 500_000, 999_998, 999_999)


def vec(name):
    with open(os.path.join(VEC, name + ".json"), encoding="utf-8") as f:
        return json.load(f)


class Properties(unittest.TestCase):
    def test_backoff_within_bounds(self):
        for a in range(1, 65):
            c = backoff.ceiling_ms(a)
            for r in SAMPLES:
                d = backoff.delay_ms(a, r)
                self.assertGreaterEqual(d, c // 2)
                self.assertLess(d, c)
                self.assertLessEqual(d, backoff.CAP_MS)

    def test_backoff_ceiling_monotone(self):
        prev = 0
        for a in range(1, 200):
            c = backoff.ceiling_ms(a)
            self.assertGreaterEqual(c, prev)
            prev = c

    def test_backoff_capped_no_overflow(self):
        self.assertEqual(backoff.ceiling_ms(10**9), backoff.CAP_MS)
        self.assertEqual(backoff.ceiling_ms(63, 5_000, 2**62), 2**62)

    def test_backoff_rejects_bad_input(self):
        for bad in ((0, 0), (-1, 0), (1, -1), (1, 1_000_000)):
            with self.assertRaises(ValueError):
                backoff.delay_ms(*bad)
        with self.assertRaises(ValueError):
            backoff.delay_ms(1, 0, 1, 10)
        with self.assertRaises(ValueError):
            backoff.delay_ms(1, 0, 10, 5)

    def test_backoff_vectors(self):
        v = vec("backoff")
        for c in v["cases"]:
            self.assertEqual(backoff.delay_ms(c["attempt"], c["r_ppm"], v["base_ms"], v["cap_ms"]), c["want_ms"], c)

    def test_state_transitions_exact(self):
        v = vec("state")
        for a, b in v["allowed"]:
            self.assertTrue(state.allowed(a, b), (a, b))
        for a, b in v["refused"]:
            self.assertFalse(state.allowed(a, b), (a, b))
            with self.assertRaises(ValueError):
                state.check(a, b)
        real = {(a, b) for a in state.STATES for b in state.STATES if a != b and state.allowed(a, b)}
        self.assertEqual(real, set(state.TRANSITIONS))
        self.assertEqual(len(real), 5)

    def test_state_done_is_terminal(self):
        for b in state.STATES:
            if b != "done":
                self.assertFalse(state.allowed("done", b))

    def test_state_dead_only_requeues(self):
        self.assertEqual({b for b in state.STATES if b != "dead" and state.allowed("dead", b)}, {"ready"})

    def test_state_refuses_unknown(self):
        for bad in ("", "queued", "READY", None):
            self.assertFalse(state.allowed(bad, "ready"))
            self.assertFalse(state.allowed("ready", bad))
            self.assertFalse(state.allowed(bad, bad))

    def test_lease_expiry_boundary(self):
        self.assertFalse(lease.expired(1000, 1000))
        self.assertTrue(lease.expired(1001, 1000))
        self.assertFalse(lease.expired(999, 1000))

    def test_lease_heartbeat_never_shortens(self):
        for until in (0, 500, 1000, 5000):
            for now in (0, 400, 1000, 4000):
                got = lease.heartbeat_until(until, now, 300)
                self.assertGreaterEqual(got, until)
                self.assertGreaterEqual(got, now + 300)

    def test_lease_heartbeat_interval_fits_three_beats(self):
        for ms in range(3, 5000):
            self.assertLessEqual(3 * lease.heartbeat_interval_ms(ms), ms)
            self.assertGreaterEqual(lease.heartbeat_interval_ms(ms), 1)
        for ms in (-1, 0, 1, 2):
            with self.assertRaises(ValueError):
                lease.heartbeat_interval_ms(ms)

    def test_lease_reap_decision(self):
        for c in vec("lease")["reap"]:
            self.assertEqual(lease.reap_decision(c["state"], c["attempts"], c["max_attempts"], c["lease_until"], c["now"]), c["want"], c)

    def test_lease_fencing_token(self):
        self.assertTrue(lease.may_finish("running", "w1", 2, "w1", 2))
        self.assertFalse(lease.may_finish("running", "w1", 2, "w1", 1))   # a stale attempt of the same worker
        self.assertFalse(lease.may_finish("running", "w1", 2, "w2", 2))
        for s in ("ready", "done", "dead"):
            self.assertFalse(lease.may_finish(s, "w1", 2, "w1", 2))


if __name__ == "__main__":
    unittest.main()
