Change made on a copy; the repository itself is untouched.

```diff
diff --git a/tests/test_stock_rules.py b/tests/test_stock_rules.py
new file mode 100644
index 0000000..d6bbd3d
--- /dev/null
+++ b/tests/test_stock_rules.py
@@ -0,0 +1,19 @@
+import unittest
+
+from warehouse.store import MemoryStore
+from warehouse.stock import Stock
+
+
+class RulesTest(unittest.TestCase):
+    def test_quantity_must_be_a_positive_int(self):
+        s = Stock(MemoryStore({"a": 3}))
+        for bad in (0, -1, 1.5, True, "1"):
+            with self.assertRaises(ValueError):
+                s.reserve("a", bad)
+
+    def test_unknown_sku_is_refused(self):
+        self.assertFalse(Stock(MemoryStore()).reserve("nope", 1))
+
+
+if __name__ == "__main__":
+    unittest.main()
diff --git a/warehouse/stock.py b/warehouse/stock.py
index 55810ee..a344523 100644
--- a/warehouse/stock.py
+++ b/warehouse/stock.py
@@ -1,18 +1,37 @@
 """Reservation of remaining stock."""
+import threading
+
+
+def _check(qty):
+    if type(qty) is not int or qty <= 0:
+        raise ValueError("qty must be a positive int")
 
 
 class Stock:
     def __init__(self, store):
         self._store = store
+        self._guard = threading.Lock()
+        self._locks = {}
+
+    def _lock_for(self, sku):
+        with self._guard:
+            lock = self._locks.get(sku)
+            if lock is None:
+                lock = self._locks[sku] = threading.Lock()
+            return lock
 
     def reserve(self, sku, qty):
-        have = self._store.get(sku)
-        if have is None or have < qty:
-            return False
-        self._store.set(sku, have - qty)
-        return True
+        _check(qty)
+        with self._lock_for(sku):
+            have = self._store.get(sku)
+            if have is None or have < qty:
+                return False
+            self._store.set(sku, have - qty)
+            return True
 
     def release(self, sku, qty):
-        have = self._store.get(sku) or 0
-        self._store.set(sku, have + qty)
-        return have + qty
+        _check(qty)
+        with self._lock_for(sku):
+            have = self._store.get(sku) or 0
+            self._store.set(sku, have + qty)
+            return have + qty
```

Files changed are listed in the diff above; tests added alongside.
