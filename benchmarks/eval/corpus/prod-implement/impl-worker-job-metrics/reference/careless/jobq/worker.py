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
        start = self._clock()
        try:
            result = job.fn()
            self._metrics.counter("jobs_processed_total").inc(queue=job.queue, outcome="ok", job=job.id)
            self._metrics.histogram("job_duration_seconds").observe(self._clock() - start, queue=job.queue)
            return result
        except Exception as exc:
            self._metrics.counter("jobs_processed_total").inc(queue=job.queue, outcome="error", reason=str(exc))
            return None
