Change made on a copy; the repository itself is untouched.

```diff
diff --git a/hooks/receiver.py b/hooks/receiver.py
index 6a8af90..8e26902 100644
--- a/hooks/receiver.py
+++ b/hooks/receiver.py
@@ -1,15 +1,38 @@
 """Applies webhook events delivered at least once by the sender."""
+import threading
 
 
 class Receiver:
     def __init__(self, apply):
         self._apply = apply
-        self._seen = set()
+        self._lock = threading.Lock()
+        self._done = set()
+        self._inflight = {}
 
     def handle(self, event):
-        eid = event.get("id")
-        if eid in self._seen:
-            return "duplicate"
-        self._apply(event)
-        self._seen.add(eid)
+        eid = event.get("id") if isinstance(event, dict) else None
+        if not isinstance(eid, str):
+            raise ValueError("event needs a string id")
+        while True:
+            with self._lock:
+                if eid in self._done:
+                    return "duplicate"
+                gate = self._inflight.get(eid)
+                mine = gate is None
+                if mine:
+                    gate = self._inflight[eid] = threading.Event()
+            if mine:
+                break
+            gate.wait()
+        try:
+            self._apply(event)
+        except BaseException:
+            with self._lock:
+                del self._inflight[eid]
+            gate.set()
+            raise
+        with self._lock:
+            self._done.add(eid)
+            del self._inflight[eid]
+        gate.set()
         return "applied"
diff --git a/tests/test_receiver_failures.py b/tests/test_receiver_failures.py
new file mode 100644
index 0000000..2e61c03
--- /dev/null
+++ b/tests/test_receiver_failures.py
@@ -0,0 +1,27 @@
+import unittest
+
+from hooks.receiver import Receiver
+
+
+class FailureTest(unittest.TestCase):
+    def test_failed_apply_is_not_remembered(self):
+        calls = []
+
+        def apply(ev):
+            calls.append(ev["id"])
+            if len(calls) == 1:
+                raise RuntimeError("boom")
+
+        r = Receiver(apply)
+        with self.assertRaises(RuntimeError):
+            r.handle({"id": "e1", "type": "t"})
+        self.assertEqual(r.handle({"id": "e1", "type": "t"}), "applied")
+        self.assertEqual(len(calls), 2)
+
+    def test_id_is_required(self):
+        with self.assertRaises(ValueError):
+            Receiver(lambda e: None).handle({"type": "t"})
+
+
+if __name__ == "__main__":
+    unittest.main()
```

Files changed are listed in the diff above; tests added alongside.
