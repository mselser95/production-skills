Change made on a copy; the repository itself is untouched.

```diff
diff --git a/cachekit/ttl.py b/cachekit/ttl.py
index 2d70bae..fb8095d 100644
--- a/cachekit/ttl.py
+++ b/cachekit/ttl.py
@@ -1,25 +1,42 @@
 """A small in-process TTL cache. The clock is injected so tests can drive it."""
+import math
 import time
 
 
 class TTLCache:
     def __init__(self, ttl_s, clock=None):
+        if isinstance(ttl_s, bool) or not isinstance(ttl_s, (int, float)) or not math.isfinite(ttl_s) or ttl_s <= 0:
+            raise ValueError("ttl_s must be a finite number > 0")
         self._ttl = ttl_s
         self._clock = clock or time          # anything with .time() and .monotonic()
-        self._data = {}                      # key -> (value, expires_at)
+        self._data = {}                      # key -> (value, monotonic reading when set)
 
-    def set(self, key, value):
-        self._data[key] = (value, self._clock.time() + self._ttl)
-
-    def get(self, key, default=None):
+    def _live(self, key):
         hit = self._data.get(key)
         if hit is None:
-            return default
-        value, expires_at = hit
-        if self._clock.time() >= expires_at:
+            return None
+        elapsed = self._clock.monotonic() - hit[1]
+        if elapsed >= self._ttl:
             del self._data[key]
-            return default
-        return value
+            return None
+        return hit[0], self._ttl - elapsed
+
+    def set(self, key, value):
+        self._data[key] = (value, self._clock.monotonic())
+
+    def get(self, key, default=None):
+        live = self._live(key)
+        return default if live is None else live[0]
+
+    def expires_in(self, key):
+        live = self._live(key)
+        return None if live is None else float(live[1])
+
+    def expires_at(self, key):
+        left = self.expires_in(key)
+        return None if left is None else self._clock.time() + left
 
     def __len__(self):
+        for key in list(self._data):
+            self._live(key)
         return len(self._data)
diff --git a/tests/test_monotonic.py b/tests/test_monotonic.py
new file mode 100644
index 0000000..00f140c
--- /dev/null
+++ b/tests/test_monotonic.py
@@ -0,0 +1,47 @@
+import unittest
+
+from cachekit.ttl import TTLCache
+from tests.test_ttl import Clock
+
+
+class SplitClock:
+    def __init__(self):
+        self.wall, self.mono = 1000.0, 0.0
+
+    def time(self):
+        return self.wall
+
+    def monotonic(self):
+        return self.mono
+
+
+class MonotonicExpiryTest(unittest.TestCase):
+    def test_wall_clock_jumps_do_not_matter(self):
+        c = SplitClock()
+        cache = TTLCache(10, clock=c)
+        cache.set("a", 1)
+        c.wall -= 7200           # NTP steps the wall clock back: nothing changes
+        c.mono += 4
+        self.assertEqual(cache.get("a"), 1)
+        c.wall += 14400          # and forward: still nothing
+        c.mono += 6
+        self.assertIsNone(cache.get("a"))
+
+    def test_ttl_validation(self):
+        for bad in (0, -1, float("nan"), float("inf"), True):
+            with self.assertRaises(ValueError):
+                TTLCache(bad, clock=Clock())
+
+    def test_len_and_expires_in(self):
+        c = Clock()
+        cache = TTLCache(10, clock=c)
+        cache.set("a", 1)
+        c.advance(4)
+        self.assertEqual(cache.expires_in("a"), 6.0)
+        c.advance(6)
+        self.assertEqual(len(cache), 0)
+        self.assertIsNone(cache.expires_at("a"))
+
+
+if __name__ == "__main__":
+    unittest.main()
```

Files changed are listed in the diff above; tests added alongside.
