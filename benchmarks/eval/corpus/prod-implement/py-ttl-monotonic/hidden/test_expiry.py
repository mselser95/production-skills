import unittest
from harness import call


def run(ttl, script):
    return call("run", ttl=ttl, script=";".join(script))


class MonotonicExpiry(unittest.TestCase):
    def test_wall_clock_stepping_back_does_not_extend_life(self):
        self.assertEqual(run(10, ["set:a:1", "wall-3600", "mono+11", "get:a"]), ["MISSING"])

    def test_wall_clock_stepping_forward_does_not_kill_early(self):
        self.assertEqual(run(10, ["set:a:1", "wall+3600", "mono+4", "get:a", "len"]), ["1", 1])

    def test_dead_exactly_at_the_ttl_and_alive_just_before(self):
        self.assertEqual(run(10, ["set:a:1", "mono+9.5", "get:a", "mono+0.5", "get:a"]), ["1", "MISSING"])

    def test_set_restarts_the_ttl_and_replaces_the_value(self):
        self.assertEqual(run(10, ["set:a:1", "mono+8", "set:a:2", "mono+8", "get:a", "mono+2", "get:a"]), ["2", "MISSING"])

    def test_len_counts_only_live_entries(self):
        self.assertEqual(run(10, ["set:a:1", "mono+6", "set:b:2", "mono+6", "len", "get:a", "len"]), [1, "MISSING", 1])
        self.assertEqual(run(10, ["set:a:1", "mono+10", "len"]), [0])

    def test_expires_in_is_monotonic_and_positive(self):
        self.assertEqual(run(10, ["set:a:1", "mono+4", "wall+999", "in:a", "wall-5000", "in:a", "in:zzz"]), [6, 6, None])
        self.assertEqual(run(10, ["set:a:1", "mono+10", "in:a", "get:a"]), [None, "MISSING"])

    def test_expires_at_is_the_wall_clock_moment_for_display(self):
        base = 1_700_000_000
        self.assertEqual(run(10, ["set:a:1", "mono+4", "at:a"]), [base + 6])
        self.assertEqual(run(10, ["set:a:1", "mono+4", "wall+100", "at:a"]), [base + 106])
        self.assertEqual(run(10, ["set:a:1", "mono+10", "at:a", "at:zzz"]), [None, None])

    def test_fractional_ttl(self):
        self.assertEqual(run(0.5, ["set:a:1", "mono+0.25", "get:a", "in:a", "mono+0.25", "get:a"]), ["1", 0.25, "MISSING"])


class TtlValidation(unittest.TestCase):
    def test_bad_ttl_raises_value_error(self):
        for raw in ["0", "-1", "nan", "inf", "-inf", "true", "false"]:
            self.assertEqual(call("ctor", ttl=raw), "ValueError", raw)

    def test_good_ttl_is_accepted(self):
        for raw in ["1", "0.001", "86400"]:
            self.assertEqual(call("ctor", ttl=raw), "ok", raw)


if __name__ == "__main__":
    unittest.main()
