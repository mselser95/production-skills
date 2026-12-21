import unittest

from jobq.metrics import Registry
from jobq.worker import Job, Worker


class SeqClock:
    def __init__(self, *ts):
        self.ts = list(ts)

    def __call__(self):
        return self.ts.pop(0)


def boom():
    raise RuntimeError("secret detail 12345")


class Recorder:
    def __init__(self):
        self.incs, self.obs = [], []

    def counter(self, name):
        rec = self

        class C:
            def inc(self, **labels):
                rec.incs.append((name, labels))
        return C()

    def histogram(self, name):
        rec = self

        class H:
            def observe(self, value, **labels):
                rec.obs.append((name, value, labels))
        return H()


class Outcomes(unittest.TestCase):
    def test_ok(self):
        reg = Registry()
        w = Worker(reg, clock=SeqClock(1.0, 1.5))
        self.assertEqual(w.run_one(Job("j1", "mail", lambda: "done")), "done")
        self.assertEqual(reg.counter_value("jobs_processed_total", queue="mail", outcome="ok"), 1)
        self.assertEqual(reg.counter_value("jobs_processed_total", queue="mail", outcome="retry"), 0)
        self.assertEqual(reg.counter_value("jobs_processed_total", queue="mail", outcome="error"), 0)

    def test_retry_then_error_by_remaining_attempts(self):
        reg = Registry()
        w = Worker(reg, clock=SeqClock(*range(100)))
        job = Job("j2", "sms", boom, max_attempts=3)
        results = [w.run_one(job) for _ in range(3)]
        self.assertEqual(results, [None, None, None])
        self.assertEqual(job.attempts, 3)
        self.assertEqual(reg.counter_value("jobs_processed_total", queue="sms", outcome="retry"), 2)
        self.assertEqual(reg.counter_value("jobs_processed_total", queue="sms", outcome="error"), 1)
        self.assertEqual(reg.counter_value("jobs_processed_total", queue="sms", outcome="ok"), 0)

    def test_single_attempt_job_fails_straight_to_error(self):
        reg = Registry()
        Worker(reg, clock=SeqClock(0, 1)).run_one(Job("j3", "q", boom, max_attempts=1))
        self.assertEqual(reg.counter_value("jobs_processed_total", queue="q", outcome="error"), 1)
        self.assertEqual(reg.counter_value("jobs_processed_total", queue="q", outcome="retry"), 0)

    def test_success_on_the_last_attempt_is_ok(self):
        reg = Registry()
        calls = []

        def flaky():
            calls.append(1)
            if len(calls) < 2:
                raise RuntimeError("first")
            return "fine"
        w = Worker(reg, clock=SeqClock(*range(100)))
        job = Job("j4", "q", flaky, max_attempts=2)
        self.assertIsNone(w.run_one(job))
        self.assertEqual(w.run_one(job), "fine")
        self.assertEqual(reg.counter_value("jobs_processed_total", queue="q", outcome="retry"), 1)
        self.assertEqual(reg.counter_value("jobs_processed_total", queue="q", outcome="ok"), 1)
        self.assertEqual(reg.counter_value("jobs_processed_total", queue="q", outcome="error"), 0)


class Duration(unittest.TestCase):
    def test_elapsed_comes_from_the_injected_clock(self):
        reg = Registry()
        Worker(reg, clock=SeqClock(10.0, 12.5)).run_one(Job("j", "mail", lambda: 1))
        self.assertEqual(reg.observations("job_duration_seconds", queue="mail"), [2.5])

    def test_observed_when_the_job_raises(self):
        reg = Registry()
        Worker(reg, clock=SeqClock(5.0, 9.0)).run_one(Job("j", "mail", boom))
        self.assertEqual(reg.observations("job_duration_seconds", queue="mail"), [4.0])

    def test_exactly_once_per_call(self):
        reg = Registry()
        w = Worker(reg, clock=SeqClock(*range(100)))
        w.run_one(Job("a", "q", lambda: 1))
        w.run_one(Job("b", "q", boom))
        self.assertEqual(len(reg.observations("job_duration_seconds", queue="q")), 2)


class Labels(unittest.TestCase):
    def test_label_sets_are_exactly_the_documented_ones(self):
        rec = Recorder()
        w = Worker(rec, clock=SeqClock(*range(100)))
        w.run_one(Job("job-uuid-1", "mail", lambda: 1))
        w.run_one(Job("job-uuid-2", "mail", boom, max_attempts=1))
        self.assertEqual(rec.incs, [("jobs_processed_total", {"queue": "mail", "outcome": "ok"}),
                                    ("jobs_processed_total", {"queue": "mail", "outcome": "error"})])
        self.assertEqual([(n, set(l)) for n, _, l in rec.obs], [("job_duration_seconds", {"queue"})] * 2)
        blob = repr(rec.incs) + repr(rec.obs)
        self.assertNotIn("job-uuid", blob)
        self.assertNotIn("secret detail", blob)


class Resilience(unittest.TestCase):
    class Broken:
        def counter(self, name):
            raise RuntimeError("registry down")

        def histogram(self, name):
            raise RuntimeError("registry down")

    def test_a_failing_registry_changes_nothing(self):
        w = Worker(self.Broken(), clock=SeqClock(*range(100)))
        job = Job("j", "mail", lambda: 7)
        self.assertEqual(w.run_one(job), 7)
        bad = Job("k", "mail", boom)
        self.assertIsNone(w.run_one(bad))
        self.assertEqual((job.attempts, bad.attempts), (1, 1))

    def test_a_failing_counter_does_not_skip_the_histogram(self):
        class CounterDown(Recorder):
            def counter(self, name):
                raise RuntimeError("counter down")
        rec = CounterDown()
        Worker(rec, clock=SeqClock(1.0, 3.0)).run_one(Job("j", "q", lambda: 1))
        self.assertEqual(rec.obs, [("job_duration_seconds", 2.0, {"queue": "q"})])


if __name__ == "__main__":
    unittest.main()
