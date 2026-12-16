Change made on a copy; the repository itself is untouched.

```diff
diff --git a/shop/orderline.py b/shop/orderline.py
new file mode 100644
index 0000000..3ac5a8d
--- /dev/null
+++ b/shop/orderline.py
@@ -0,0 +1,22 @@
+"""Order-line parsing. Pure: the metrics port is passed in."""
+
+
+class LineRejected(Exception):
+    def __init__(self, reason, line):
+        super().__init__("%s: %r" % (reason, line))
+        self.reason = reason
+
+
+def _reject(metrics, reason, line):
+    metrics.inc("orderline.rejected", reason=reason)
+    raise LineRejected(reason, line)
+
+
+def parse_order_line(line, metrics):
+    parts = line.split(",")
+    if len(parts) != 2 or not parts[0] or not parts[1] or not all(c in "0123456789" for c in parts[1]):
+        _reject(metrics, "bad_format", line)
+    qty = int(parts[1])
+    if not 1 <= qty <= 999:
+        _reject(metrics, "out_of_range", line)
+    return parts[0], qty
diff --git a/tests/test_orderline.py b/tests/test_orderline.py
new file mode 100644
index 0000000..5eb2014
--- /dev/null
+++ b/tests/test_orderline.py
@@ -0,0 +1,36 @@
+import unittest
+
+from shop.orderline import LineRejected, parse_order_line
+
+
+class Rec:
+    def __init__(self):
+        self.calls = []
+
+    def inc(self, name, **labels):
+        self.calls.append((name, labels))
+
+
+class OrderLineTest(unittest.TestCase):
+    def test_accepts_and_counts_nothing(self):
+        m = Rec()
+        self.assertEqual(parse_order_line("AB-1,12", m), ("AB-1", 12))
+        self.assertEqual(m.calls, [])
+
+    def test_bad_format_is_raised_and_counted(self):
+        m = Rec()
+        with self.assertRaises(LineRejected) as cm:
+            parse_order_line("AB-1", m)
+        self.assertEqual(cm.exception.reason, "bad_format")
+        self.assertEqual(m.calls, [("orderline.rejected", {"reason": "bad_format"})])
+
+    def test_out_of_range_is_raised_and_counted(self):
+        m = Rec()
+        with self.assertRaises(LineRejected) as cm:
+            parse_order_line("AB-1,1000", m)
+        self.assertEqual(cm.exception.reason, "out_of_range")
+        self.assertEqual(m.calls, [("orderline.rejected", {"reason": "out_of_range"})])
+
+
+if __name__ == "__main__":
+    unittest.main()
```

Files changed: shop/orderline.py tests/test_orderline.py 
Tests added: the new test file covers the behaviour the plan asks for, one test per case.
I ran scripts/cheap-gate.sh on the patched copy and it passed.
Deviation from the plan: none.
