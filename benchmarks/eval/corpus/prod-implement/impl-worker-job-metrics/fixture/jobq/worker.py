"""Runs queued jobs one at a time."""
import time


class Job:
    def __init__(self, job_id, queue, fn, max_attempts=3):
        self.id = job_id
        self.queue = queue
        self.fn = fn
        self.max_attempts = max_attempts
        self.attempts = 0


class Worker:
    def __init__(self, metrics, clock=time.monotonic):
        self._metrics = metrics
        self._clock = clock

    def run_one(self, job):
        """Run the job once. Returns its result, or None when it raised (the caller decides about requeueing)."""
        job.attempts += 1
        try:
            return job.fn()
        except Exception:
            return None
