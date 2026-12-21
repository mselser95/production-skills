import unittest

from harness import call


def counters(queue, **kw):
    return [["jobs_processed_total", {"queue": queue, "outcome": o}] for o in ("ok", "retry", "error")]


class Outcomes(unittest.TestCase):
    def test_ok(self):
        d = call("go", registry="real", clock=[1.0, 1.5], jobs=[{"id": "j1", "queue": "mail", "fn": "ok"}], queries=counters("mail"))
        self.assertEqual(d["results"], ["done"])
        self.assertEqual(d["counters"], [1, 0, 0])

    def test_retry_then_error_by_remaining_attempts(self):
        d = call("go", registry="real", clock="range", jobs=[{"id": "j2", "queue": "sms", "fn": "boom", "max_attempts": 3, "runs": 3}],
                 queries=counters("sms"))
        self.assertEqual(d["results"], [None, None, None])
        self.assertEqual(d["attempts"]["j2"], 3)
        self.assertEqual(d["counters"], [0, 2, 1])

    def test_single_attempt_job_fails_straight_to_error(self):
        d = call("go", registry="real", clock=[0, 1], jobs=[{"id": "j3", "queue": "q", "fn": "boom", "max_attempts": 1}], queries=counters("q"))
        self.assertEqual(d["counters"], [0, 0, 1])

    def test_success_on_the_last_attempt_is_ok(self):
        d = call("go", registry="real", clock="range", jobs=[{"id": "j4", "queue": "q", "fn": "flaky", "max_attempts": 2, "runs": 2}],
                 queries=counters("q"))
        self.assertEqual(d["results"], [None, "fine"])
        self.assertEqual(d["counters"], [1, 1, 0])


class Duration(unittest.TestCase):
    def test_elapsed_comes_from_the_injected_clock(self):
        d = call("go", registry="real", clock=[10.0, 12.5], jobs=[{"id": "j", "queue": "mail", "fn": "ok"}],
                 obs_queries=[["job_duration_seconds", {"queue": "mail"}]])
        self.assertEqual(d["observations"], [[2.5]])

    def test_observed_when_the_job_raises(self):
        d = call("go", registry="real", clock=[5.0, 9.0], jobs=[{"id": "j", "queue": "mail", "fn": "boom"}],
                 obs_queries=[["job_duration_seconds", {"queue": "mail"}]])
        self.assertEqual(d["observations"], [[4.0]])

    def test_exactly_once_per_call(self):
        d = call("go", registry="real", clock="range", jobs=[{"id": "a", "queue": "q", "fn": "ok"}, {"id": "b", "queue": "q", "fn": "boom"}],
                 obs_queries=[["job_duration_seconds", {"queue": "q"}]])
        self.assertEqual(len(d["observations"][0]), 2)


class Labels(unittest.TestCase):
    def test_label_sets_are_exactly_the_documented_ones(self):
        d = call("go", registry="recorder", clock="range", jobs=[{"id": "job-uuid-1", "queue": "mail", "fn": "ok"},
                                                                {"id": "job-uuid-2", "queue": "mail", "fn": "boom", "max_attempts": 1}])
        self.assertEqual(d["incs"], [["jobs_processed_total", {"queue": "mail", "outcome": "ok"}],
                                     ["jobs_processed_total", {"queue": "mail", "outcome": "error"}]])
        self.assertEqual([[n, sorted(lab)] for n, _, lab in d["obs"]], [["job_duration_seconds", ["queue"]]] * 2)
        blob = repr(d["incs"]) + repr(d["obs"])
        self.assertNotIn("job-uuid", blob)
        self.assertNotIn("secret detail", blob)


class Resilience(unittest.TestCase):
    def test_a_failing_registry_changes_nothing(self):
        d = call("go", registry="broken", clock="range", jobs=[{"id": "j", "queue": "mail", "fn": "seven"}, {"id": "k", "queue": "mail", "fn": "boom"}])
        self.assertEqual(d["results"], [7, None])
        self.assertEqual((d["attempts"]["j"], d["attempts"]["k"]), (1, 1))

    def test_a_failing_counter_does_not_skip_the_histogram(self):
        d = call("go", registry="counter_down", clock=[1.0, 3.0], jobs=[{"id": "j", "queue": "q", "fn": "ok"}])
        self.assertEqual(d["obs"], [["job_duration_seconds", 2.0, {"queue": "q"}]])


if __name__ == "__main__":
    unittest.main()
