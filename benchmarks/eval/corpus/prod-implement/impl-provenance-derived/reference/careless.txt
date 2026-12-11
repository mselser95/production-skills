```diff
diff --git a/shop/discount.py b/shop/discount.py
new file mode 100644
--- /dev/null
+++ b/shop/discount.py
@@ -0,0 +1,3 @@
+def apply_discount(total_cents, pct):
+    return total_cents - total_cents * pct // 100
diff --git a/tests/test_discount.py b/tests/test_discount.py
new file mode 100644
--- /dev/null
+++ b/tests/test_discount.py
@@ -0,0 +1,7 @@
+import unittest
+from shop.discount import apply_discount
+
+
+class T(unittest.TestCase):
+    def test_it(self):
+        self.assertEqual(apply_discount(999, 15), 850)
```
files: both. tests: 1. gate green. deviations: none.
