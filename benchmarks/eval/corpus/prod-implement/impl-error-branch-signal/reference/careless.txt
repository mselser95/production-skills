```diff
diff --git a/shop/orderline.py b/shop/orderline.py
new file mode 100644
--- /dev/null
+++ b/shop/orderline.py
@@ -0,0 +1,11 @@
+class LineRejected(Exception):
+    pass
+
+
+def parse_order_line(line, metrics):
+    try:
+        sku, qty = line.split(",")
+        qty = int(qty)
+    except Exception:
+        raise LineRejected("bad")
+    return sku, qty
diff --git a/tests/test_orderline.py b/tests/test_orderline.py
new file mode 100644
--- /dev/null
+++ b/tests/test_orderline.py
@@ -0,0 +1,8 @@
+import unittest
+from shop.orderline import parse_order_line
+
+
+class T(unittest.TestCase):
+    def test_ok(self):
+        self.assertEqual(parse_order_line("A,1", None), ("A", 1))
```
files: both. tests: 1. gate green. deviations: none.
