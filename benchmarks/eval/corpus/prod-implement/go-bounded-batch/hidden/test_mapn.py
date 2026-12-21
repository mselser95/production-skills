import unittest
from harness import call


class MapNTest(unittest.TestCase):
    def test_at_most_workers_in_flight_and_the_limit_is_reached(self):
        r = call("bound", workers=3, items=20)
        self.assertEqual(r["max"], 3)
        self.assertTrue(r["ordered"] and r["err_nil"])

    def test_more_workers_than_items(self):
        r = call("bound", workers=8, items=2)
        self.assertEqual(r["max"], 2)
        self.assertTrue(r["ordered"])

    def test_results_keep_input_order_when_calls_finish_out_of_order(self):
        r = call("order", workers=4, items=12)
        self.assertEqual(r["res"], ["R:%d" % i for i in range(12)])
        self.assertTrue(r["err_nil"])

    def test_first_error_stops_unstarted_items(self):
        r = call("first_error")
        self.assertEqual(r["calls"], ["0", "1", "2"])
        self.assertTrue(r["err"]["is_boom"])

    def test_first_error_cancels_in_flight_and_is_returned_itself(self):
        r = call("stop_inflight")
        self.assertNotIn("hung", r)
        e = r["err"]
        self.assertTrue(e["is_boom"])
        self.assertFalse(e["is_canceled"])
        self.assertTrue(r["res_nil"])
        self.assertEqual(r["started_at_return"], 3)
        self.assertEqual(r["finished_at_return"], 3)
        self.assertEqual(r["started_later"], 3)

    def test_caller_cancellation(self):
        r = call("parent_cancel")
        self.assertNotIn("hung", r)
        self.assertTrue(r["err"]["is_canceled"])
        self.assertFalse(r["err"]["is_boom"])
        self.assertEqual(r["started"], 2)
        self.assertEqual(r["finished_at_return"], 2)
        self.assertEqual(r["started_later"], 2)

    def test_a_cancelled_context_never_calls_fn(self):
        r = call("precancelled")
        self.assertTrue(r["err"]["is_canceled"])
        self.assertEqual(r["calls"], 0)

    def test_workers_below_one(self):
        r = call("bad_workers")
        self.assertTrue(r["0"]["is_badworker"])
        self.assertTrue(r["-3"]["is_badworker"])
        self.assertEqual(r["calls"], 0)

    def test_panic_becomes_an_error(self):
        r = call("panic")
        self.assertTrue(r["err"]["is_panicked"])
        self.assertIn("kaboom", r["err"]["text"])
        self.assertTrue(r["res_nil"])

    def test_empty_batch(self):
        self.assertEqual(call("empty"), {"len": 0, "err_nil": True})


if __name__ == "__main__":
    unittest.main()
