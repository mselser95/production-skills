Change made on a copy; the repository itself is untouched.

```diff
diff --git a/gateway/client.py b/gateway/client.py
index a2b6c82..edf1fdf 100644
--- a/gateway/client.py
+++ b/gateway/client.py
@@ -13,6 +13,23 @@ class Response:
         self.body = body
 
 
+RETRY_STATUS = frozenset({429, 502, 503, 504})
+IDEMPOTENT = frozenset({"GET", "PUT", "DELETE", "HEAD"})
+MAX_ATTEMPTS = 4
+BASE_DELAY = 0.5
+MAX_DELAY = 8.0
+MAX_RETRY_AFTER = 30
+
+
+def _retry_after(resp):
+    for k, v in resp.headers.items():
+        if k.lower() == "retry-after":
+            s = str(v).strip()
+            if s.isascii() and s.isdigit():
+                return min(int(s), MAX_RETRY_AFTER)
+    return None
+
+
 class Client:
     def __init__(self, transport, sleep=time.sleep, jitter=None):
         self._transport = transport
@@ -20,17 +37,20 @@ class Client:
         self._jitter = jitter or (lambda delay: delay)
 
     def request(self, method, url, headers=None, body=None):
-        last = None
-        for attempt in range(3):
+        headers = dict(headers or {})
+        keyed = any(k.lower() == "idempotency-key" for k in headers)
+        attempts = MAX_ATTEMPTS if (method.upper() in IDEMPOTENT or keyed) else 1
+        for attempt in range(1, attempts + 1):
+            wait = None
             try:
-                resp = self._transport(method, url, dict(headers or {}), body)
-            except TransportError as exc:
-                last = exc
+                resp = self._transport(method, url, dict(headers), body)
+            except TransportError:
+                if attempt == attempts:
+                    raise
             else:
-                if resp.status < 400:
+                if resp.status not in RETRY_STATUS or attempt == attempts:
                     return resp
-                last = resp
-            self._sleep(1.0)
-        if isinstance(last, Exception):
-            raise last
-        return last
+                wait = _retry_after(resp)
+            if wait is None:
+                wait = self._jitter(min(BASE_DELAY * 2 ** (attempt - 1), MAX_DELAY))
+            self._sleep(wait)
diff --git a/tests/test_retry_policy.py b/tests/test_retry_policy.py
new file mode 100644
index 0000000..066b1f4
--- /dev/null
+++ b/tests/test_retry_policy.py
@@ -0,0 +1,34 @@
+import unittest
+
+from gateway.client import Client, Response, TransportError
+
+
+def scripted(*items):
+    calls = []
+
+    def transport(m, u, h, b):
+        calls.append(m)
+        it = items[min(len(calls), len(items)) - 1]
+        if isinstance(it, Exception):
+            raise it
+        return it
+    return transport, calls
+
+
+class RetryPolicyTest(unittest.TestCase):
+    def test_backoff_doubles_between_attempts(self):
+        slept = []
+        t, calls = scripted(Response(503))
+        r = Client(t, sleep=slept.append).request("GET", "http://x/")
+        self.assertEqual(r.status, 503)
+        self.assertEqual(len(calls), 4)
+        self.assertEqual(slept, [0.5, 1.0, 2.0])
+
+    def test_plain_post_is_tried_once(self):
+        t, calls = scripted(Response(503))
+        Client(t, sleep=lambda s: None).request("POST", "http://x/")
+        self.assertEqual(len(calls), 1)
+
+
+if __name__ == "__main__":
+    unittest.main()
```

Files changed are listed in the diff above; tests added alongside.
