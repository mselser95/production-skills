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

    def _emit(self, queue, outcome, elapsed):
        try:
            self._metrics.counter("jobs_processed_total").inc(queue=queue, outcome=outcome)
        except Exception:
            pass
        try:
            self._metrics.histogram("job_duration_seconds").observe(elapsed, queue=queue)
        except Exception:
            pass

    def run_one(self, job):
        """Run the job once. Returns its result, or None when it raised (the caller decides about requeueing)."""
        job.attempts += 1
        start = self._clock()
        outcome, result = "ok", None
        try:
            result = job.fn()
        except Exception:
            outcome = "retry" if job.attempts < job.max_attempts else "error"
        self._emit(job.queue, outcome, self._clock() - start)
        return result
