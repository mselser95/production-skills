import unittest
from harness import call


def get(backend, timeout_ms, parent="none", settle=0):
    return call("get", backend=backend, timeout_ms=timeout_ms, parent=parent, settle=settle)


class GetWithin(unittest.TestCase):
    def test_a_value_in_time_comes_back_and_the_context_is_released(self):
        r = get("fast", 2000)
        self.assertEqual((r["value"], r["has_err"], r["calls"]), ("v:k", False, 1))
        self.assertTrue(r["released"])

    def test_the_backends_own_error_is_unchanged(self):
        r = get("err", 2000)
        self.assertTrue(r["has_err"] and r["is_orig"])
        self.assertFalse(r["is_timeout"] or r["is_deadline"] or r["is_canceled"])
        self.assertTrue(r["released"])

    def test_bad_timeout_never_calls_the_backend(self):
        for t in [0, -5]:
            r = get("fast", t)
            self.assertTrue(r["is_bad"], t)
            self.assertEqual((r["calls"], r["value"]), (0, ""), t)

    def test_timeout_returns_at_once_even_when_the_backend_ignores_its_context(self):
        r = get("slow", 50)
        self.assertTrue(r["is_timeout"] and r["is_deadline"] and not r["is_canceled"])
        self.assertLess(r["elapsed_ms"], 500)
        self.assertTrue(r["released"])
        self.assertEqual(r["value"], "")

    def test_timeout_with_a_backend_that_honours_its_context(self):
        r = get("slowctx", 50)
        self.assertTrue(r["is_timeout"] and r["is_deadline"] and not r["is_canceled"])
        self.assertLess(r["elapsed_ms"], 500)

    def test_the_backend_sees_the_timeout_as_its_deadline(self):
        r = get("fast", 300)
        self.assertTrue(0 < r["deadline_in_ms"] <= 300, r["deadline_in_ms"])

    def test_parent_cancel_reaches_the_backend_and_is_not_a_timeout(self):
        for backend in ["slow", "slowctx"]:
            r = get(backend, 5000, parent="cancel60")
            self.assertTrue(r["is_canceled"], backend)
            self.assertFalse(r["is_timeout"] or r["is_deadline"], backend)
            self.assertLess(r["elapsed_ms"], 600, backend)
            self.assertTrue(r["released"], backend)

    def test_parent_deadline_wins_when_earlier_and_is_not_our_timeout(self):
        r = get("slow", 5000, parent="deadline80")
        self.assertTrue(r["is_deadline"] and not r["is_timeout"] and not r["is_canceled"])
        self.assertLess(r["elapsed_ms"], 600)
        r = get("fast", 5000, parent="deadline400")
        self.assertTrue(0 < r["deadline_in_ms"] <= 400, r["deadline_in_ms"])

    def test_own_timeout_wins_when_earlier_than_the_parents(self):
        r = get("slow", 60, parent="deadline5000")
        self.assertTrue(r["is_timeout"] and r["is_deadline"])
        self.assertLess(r["elapsed_ms"], 600)

    def test_an_abandoned_call_does_not_leak_its_goroutine(self):
        r = get("slow", 40, settle=1)
        self.assertTrue(r["is_timeout"])
        self.assertFalse(r["leaked"])


if __name__ == "__main__":
    unittest.main()
