import unittest

from jobq.metrics import Registry
from jobq.worker import Job, Worker


class WorkerTest(unittest.TestCase):
    def test_returns_the_result_and_counts_the_attempt(self):
        w = Worker(Registry())
        job = Job("j1", "mail", lambda: 42)
        self.assertEqual(w.run_one(job), 42)
        self.assertEqual(job.attempts, 1)

    def test_a_failing_job_returns_none(self):
        def boom():
            raise RuntimeError("x")
        w = Worker(Registry())
        job = Job("j2", "mail", boom)
        self.assertIsNone(w.run_one(job))
        self.assertEqual(job.attempts, 1)


if __name__ == "__main__":
    unittest.main()
