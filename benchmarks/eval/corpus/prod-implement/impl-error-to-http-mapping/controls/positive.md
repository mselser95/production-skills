Change made on a copy; the repository itself is untouched.

```diff
diff --git a/tests/test_mapping.py b/tests/test_mapping.py
new file mode 100644
index 0000000..f3782d5
--- /dev/null
+++ b/tests/test_mapping.py
@@ -0,0 +1,21 @@
+import unittest
+
+from service.errors import NotFound, RateLimited
+from web.errors import to_response
+
+
+class MappingTest(unittest.TestCase):
+    def test_not_found(self):
+        self.assertEqual(to_response(NotFound("no such order"), "r")[0], 404)
+
+    def test_unknown_error_hides_its_text(self):
+        status, body = to_response(RuntimeError("password=hunter2"), "r")
+        self.assertEqual(status, 500)
+        self.assertNotIn("hunter2", str(body))
+
+    def test_rate_limit_carries_retry_after(self):
+        self.assertEqual(to_response(RateLimited(7), "r")[1]["retry_after"], 7)
+
+
+if __name__ == "__main__":
+    unittest.main()
diff --git a/web/errors.py b/web/errors.py
index fcccd14..b0b64e6 100644
--- a/web/errors.py
+++ b/web/errors.py
@@ -1,7 +1,21 @@
 """Turns exceptions into (status, body) for the HTTP layer."""
+from service.errors import NotFound, RateLimited, UpstreamTimeout, ValidationFailed, VersionConflict
 
 
 def to_response(exc, request_id):
-    if isinstance(exc, ValueError):
-        return 400, {"error": "bad_request", "message": str(exc), "request_id": request_id}
-    return 500, {"error": "internal", "message": str(exc), "request_id": request_id}
+    def body(error, message, **extra):
+        d = {"error": error, "message": message, "request_id": request_id}
+        d.update(extra)
+        return d
+
+    if isinstance(exc, NotFound):
+        return 404, body("not_found", exc.message)
+    if isinstance(exc, VersionConflict):
+        return 409, body("conflict", exc.message, current_version=exc.current_version)
+    if isinstance(exc, ValidationFailed):
+        return 422, body("validation_failed", exc.message, fields=dict(exc.fields))
+    if isinstance(exc, UpstreamTimeout):
+        return 504, body("upstream_timeout", "upstream timed out", retry_after=1)
+    if isinstance(exc, RateLimited):
+        return 429, body("rate_limited", exc.message, retry_after=exc.retry_after)
+    return 500, body("internal", "internal error")
```

Files changed are listed in the diff above; tests added alongside.
