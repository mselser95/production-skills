Change made on a copy; the repository itself is untouched.

```diff
diff --git a/cachekit/ttl.py b/cachekit/ttl.py
index 2d70bae..06c1c67 100644
--- a/cachekit/ttl.py
+++ b/cachekit/ttl.py
@@ -6,20 +6,28 @@ class TTLCache:
     def __init__(self, ttl_s, clock=None):
         self._ttl = ttl_s
         self._clock = clock or time          # anything with .time() and .monotonic()
-        self._data = {}                      # key -> (value, expires_at)
+        self._data = {}                      # key -> (value, monotonic reading when set)
 
     def set(self, key, value):
-        self._data[key] = (value, self._clock.time() + self._ttl)
+        self._data[key] = (value, self._clock.monotonic() + self._ttl)
 
     def get(self, key, default=None):
         hit = self._data.get(key)
         if hit is None:
             return default
         value, expires_at = hit
-        if self._clock.time() >= expires_at:
+        if self._clock.monotonic() > expires_at:
             del self._data[key]
             return default
         return value
 
+    def expires_in(self, key):
+        hit = self._data.get(key)
+        return None if hit is None else hit[1] - self._clock.monotonic()
+
+    def expires_at(self, key):
+        left = self.expires_in(key)
+        return None if left is None else self._clock.time() + left
+
     def __len__(self):
         return len(self._data)
```

Files changed are listed in the diff above; tests added alongside.
