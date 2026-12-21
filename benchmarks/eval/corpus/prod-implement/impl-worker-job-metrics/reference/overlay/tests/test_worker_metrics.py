import unittest

from jobq.metrics import Registry
from jobq.worker import Job, Worker


class MetricsTest(unittest.TestCase):
    def test_success_is_counted_once(self):
        reg = Registry()
        Worker(reg).run_one(Job("j", "mail", lambda: 1))
        self.assertEqual(reg.counter_value("jobs_processed_total", queue="mail", outcome="ok"), 1)

    def test_last_failure_is_an_error_and_earlier_ones_are_retries(self):
        reg = Registry()
        w = Worker(reg)
        job = Job("j", "mail", lambda: 1 / 0, max_attempts=2)
        w.run_one(job)
        w.run_one(job)
        self.assertEqual(reg.counter_value("jobs_processed_total", queue="mail", outcome="retry"), 1)
        self.assertEqual(reg.counter_value("jobs_processed_total", queue="mail", outcome="error"), 1)


if __name__ == "__main__":
    unittest.main()
