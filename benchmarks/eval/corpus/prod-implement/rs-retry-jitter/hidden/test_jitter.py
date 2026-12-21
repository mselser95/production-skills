import unittest
from harness import call


def run(**kw):
    kw.setdefault("jitter", "max")
    kw.setdefault("script", "")
    return call("run", **kw)


class JitterRetryTest(unittest.TestCase):
    def test_upper_bound_doubles_then_sticks_at_the_cap(self):
        r = run(max=7, base_ms=100, cap_ms=1000)
        self.assertEqual(r["bounds_ms"], [100, 200, 400, 800, 1000, 1000])
        self.assertEqual(r["result"], "exhausted:7")

    def test_sleep_is_exactly_what_the_jitter_returned(self):
        self.assertEqual(run(max=4, base_ms=100, cap_ms=10000, jitter="zero")["sleeps_ms"], [0, 0, 0])
        self.assertEqual(run(max=4, base_ms=100, cap_ms=10000, jitter="half")["sleeps_ms"], [50, 100, 200])
        self.assertEqual(run(max=4, base_ms=100, cap_ms=10000, jitter="max")["sleeps_ms"], [100, 200, 400])

    def test_no_sleep_after_the_last_attempt(self):
        r = run(max=3, base_ms=10, cap_ms=100)
        self.assertEqual(len(r["sleeps_ms"]), 2)
        self.assertEqual(len(r["bounds_ms"]), 2)
        self.assertEqual(r["calls"], 3)
        self.assertEqual(r["result"], "exhausted:3")

    def test_retry_after_is_a_floor_not_capped(self):
        r = run(max=4, base_ms=100, cap_ms=1000, jitter="zero", script="R:5000,R:50,R")
        self.assertEqual(r["sleeps_ms"], [5000, 50, 0])
        self.assertEqual(r["bounds_ms"], [100, 200, 400])

    def test_jittered_value_wins_over_a_smaller_retry_after(self):
        r = run(max=3, base_ms=100, cap_ms=1000, jitter="max", script="R:10,R:10")
        self.assertEqual(r["sleeps_ms"], [100, 200])

    def test_fatal_stops_without_sleep_or_jitter(self):
        r = run(max=5, base_ms=100, cap_ms=1000, script="R,F:bad request")
        self.assertEqual(r["result"], "fatal:bad request")
        self.assertEqual(r["calls"], 2)
        self.assertEqual(len(r["sleeps_ms"]), 1)
        self.assertEqual(len(r["bounds_ms"]), 1)
        r = run(max=5, base_ms=100, cap_ms=1000, script="F:x")
        self.assertEqual((r["calls"], r["sleeps_ms"], r["bounds_ms"]), (1, [], []))

    def test_success_returns_straight_away(self):
        r = run(max=5, base_ms=100, cap_ms=1000, script="R,R,OK")
        self.assertEqual(r["result"], "ok:3")
        self.assertEqual(len(r["sleeps_ms"]), 2)

    def test_invalid_policies_never_call_the_operation(self):
        for kw in [dict(max=0, base_ms=100, cap_ms=1000), dict(max=3, base_ms=0, cap_ms=1000), dict(max=3, base_ms=100, cap_ms=99)]:
            r = run(**kw)
            self.assertEqual(r["result"], "invalid", kw)
            self.assertEqual(r["calls"], 0, kw)

    def test_huge_attempt_counts_do_not_overflow(self):
        r = run(max=90, base_ms=100, cap_ms=60000, jitter="zero")
        self.assertEqual(r["result"], "exhausted:90")
        self.assertEqual(len(r["bounds_ms"]), 89)
        self.assertTrue(all(b <= 60000 for b in r["bounds_ms"]))
        self.assertEqual(r["bounds_ms"][-1], 60000)


if __name__ == "__main__":
    unittest.main()
