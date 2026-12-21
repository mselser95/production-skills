import unittest
from harness import call


class GracefulDrainTest(unittest.TestCase):
    def test_cancel_waits_for_running_handlers_and_leaves_the_queue_alone(self):
        r = call("drain_clean")
        self.assertFalse(r["returned_while_running"])
        self.assertEqual(r["err"], "nil")
        self.assertEqual(r["started"], 2)
        self.assertEqual(r["finished_at_return"], 2)
        self.assertEqual(r["queued_left"], 2)

    def test_no_job_is_started_after_the_cancellation(self):
        r = call("no_new_after_cancel")
        self.assertEqual(r["hung"], 0)
        self.assertEqual(r["handled_b"], 0)

    def test_stuck_handlers_are_given_up_on_at_the_drain_timeout(self):
        r = call("drain_timeout")
        self.assertEqual(r["err"], "drain_timeout")
        self.assertGreaterEqual(r["elapsed_ms"], 190)
        self.assertLess(r["elapsed_ms"], 1500)

    def test_closing_the_channel_still_ends_the_run_cleanly(self):
        self.assertEqual(call("closed_channel"), {"err": "nil", "handled": 8})

    def test_a_cancelled_context_starts_nothing(self):
        r = call("precancelled")
        self.assertEqual(r, {"err": "nil", "handled": 0, "queued_left": 2})

    def test_bad_configuration_is_refused_up_front(self):
        r = call("bad_config")
        for k in ["workers0", "workers_neg", "nil_handle", "nil_jobs", "neg_drain"]:
            self.assertEqual(r[k], "bad_config", k)
        self.assertEqual(r["zero_drain_runs"], "nil")

    def test_concurrency_is_still_bounded_by_workers(self):
        r = call("concurrency")
        self.assertEqual(r["err"], "nil")
        self.assertEqual(r["max"], 3)


if __name__ == "__main__":
    unittest.main()
