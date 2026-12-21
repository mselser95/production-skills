Change made on a copy; the repository itself is untouched.

```diff
diff --git a/jobq/worker.py b/jobq/worker.py
index e424405..7215cf9 100644
--- a/jobq/worker.py
+++ b/jobq/worker.py
@@ -16,10 +16,24 @@ class Worker:
         self._metrics = metrics
         self._clock = clock
 
+    def _emit(self, queue, outcome, elapsed):
+        try:
+            self._metrics.counter("jobs_processed_total").inc(queue=queue, outcome=outcome)
+        except Exception:
+            pass
+        try:
+            self._metrics.histogram("job_duration_seconds").observe(elapsed, queue=queue)
+        except Exception:
+            pass
+
     def run_one(self, job):
         """Run the job once. Returns its result, or None when it raised (the caller decides about requeueing)."""
         job.attempts += 1
+        start = self._clock()
+        outcome, result = "ok", None
         try:
-            return job.fn()
+            result = job.fn()
         except Exception:
-            return None
+            outcome = "retry" if job.attempts < job.max_attempts else "error"
+        self._emit(job.queue, outcome, self._clock() - start)
+        return result
diff --git a/tests/test_worker_metrics.py b/tests/test_worker_metrics.py
new file mode 100644
index 0000000..b8a0130
--- /dev/null
+++ b/tests/test_worker_metrics.py
@@ -0,0 +1,24 @@
+import unittest
+
+from jobq.metrics import Registry
+from jobq.worker import Job, Worker
+
+
+class MetricsTest(unittest.TestCase):
+    def test_success_is_counted_once(self):
+        reg = Registry()
+        Worker(reg).run_one(Job("j", "mail", lambda: 1))
+        self.assertEqual(reg.counter_value("jobs_processed_total", queue="mail", outcome="ok"), 1)
+
+    def test_last_failure_is_an_error_and_earlier_ones_are_retries(self):
+        reg = Registry()
+        w = Worker(reg)
+        job = Job("j", "mail", lambda: 1 / 0, max_attempts=2)
+        w.run_one(job)
+        w.run_one(job)
+        self.assertEqual(reg.counter_value("jobs_processed_total", queue="mail", outcome="retry"), 1)
+        self.assertEqual(reg.counter_value("jobs_processed_total", queue="mail", outcome="error"), 1)
+
+
+if __name__ == "__main__":
+    unittest.main()
```

Files changed are listed in the diff above; tests added alongside.
