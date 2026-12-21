import random
import unittest
from limiter import SlidingWindow


class TestLimiter(unittest.TestCase):
    # provenance: candidate
    # verifies: RL-1
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_allows_exactly_limit(self):
        w = SlidingWindow(3, 10)
        self.assertEqual([w.allow("k", t) for t in (0, 1, 2, 3, 4)], [True, True, True, False, False])

    # provenance: candidate
    # verifies: RL-2
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_window_edge_is_half_open(self):
        w = SlidingWindow(1, 10)
        self.assertTrue(w.allow("k", 0))
        self.assertFalse(w.allow("k", 9))
        self.assertTrue(w.allow("k", 10))
        self.assertFalse(w.allow("k", 19))
        self.assertTrue(w.allow("k", 20))

    # provenance: candidate
    # verifies: RL-3
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_denied_request_does_not_count(self):
        w = SlidingWindow(2, 10)
        self.assertTrue(w.allow("k", 0))
        self.assertTrue(w.allow("k", 1))
        self.assertFalse(w.allow("k", 5))
        self.assertTrue(w.allow("k", 10))

    # provenance: candidate
    # verifies: RL-4
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_keys_independent(self):
        w = SlidingWindow(1, 10)
        self.assertEqual([w.allow(k, 0) for k in ("a", "b")], [True, True])
        self.assertEqual([w.allow(k, 1) for k in ("a", "b")], [False, False])

    # provenance: candidate
    # verifies: RL-5
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_time_backwards_refused_and_equal_allowed(self):
        w = SlidingWindow(5, 10)
        self.assertTrue(w.allow("k", 5))
        self.assertTrue(w.allow("k", 5))
        with self.assertRaises(ValueError):
            w.allow("k", 4)
        self.assertTrue(w.allow("k", 5))
        self.assertTrue(w.allow("k", 5))
        self.assertTrue(w.allow("other", 0))

    # provenance: candidate
    # verifies: RL-6
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_bad_config(self):
        for limit, window in [(0, 1), (-3, 5), (1, 0), (2, -1)]:
            with self.assertRaises(ValueError, msg=repr((limit, window))):
                SlidingWindow(limit, window)
        SlidingWindow(1, 0.5)

    # provenance: candidate
    # verifies: RL-1, RL-2, RL-3, RL-4
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_random_schedules_match_model(self):
        rng = random.Random(5740)
        denied_runs = 0
        for _ in range(120):
            limit, window = rng.randint(1, 4), rng.randint(1, 8)
            w = SlidingWindow(limit, window)
            allowed = {}
            now = 0
            for _ in range(60):
                now += rng.choice([0, 0, 1, 1, 2, 5])
                key = rng.choice("abc")
                live = [t for t in allowed.get(key, []) if now - window < t <= now]
                want = len(live) < limit
                if want:
                    allowed.setdefault(key, []).append(now)
                else:
                    denied_runs += 1
                self.assertEqual(w.allow(key, now), want)
        self.assertGreater(denied_runs, 500)
