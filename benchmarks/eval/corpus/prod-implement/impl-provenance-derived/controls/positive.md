Change made on a copy; the repository itself is untouched.

```diff
diff --git a/shop/discount.py b/shop/discount.py
new file mode 100644
index 0000000..6199034
--- /dev/null
+++ b/shop/discount.py
@@ -0,0 +1,10 @@
+"""Discounts. Pure, integer cents."""
+
+
+def apply_discount(total_cents, pct):
+    for v in (total_cents, pct):
+        if type(v) is not int:
+            raise ValueError("integer required: %r" % (v,))
+    if total_cents < 0 or not 0 <= pct <= 100:
+        raise ValueError("out of range: total=%r pct=%r" % (total_cents, pct))
+    return total_cents - total_cents * pct // 100
diff --git a/tests/test_discount.py b/tests/test_discount.py
new file mode 100644
index 0000000..2c20efe
--- /dev/null
+++ b/tests/test_discount.py
@@ -0,0 +1,24 @@
+import unittest
+
+from shop.discount import apply_discount
+
+
+class DiscountTest(unittest.TestCase):
+    def test_result_never_negative_or_above_total(self):
+        for tot in range(0, 300, 11):
+            for pct in range(0, 101, 10):
+                self.assertTrue(0 <= apply_discount(tot, pct) <= tot)
+
+    def test_result_is_int(self):
+        self.assertIs(type(apply_discount(999, 15)), int)
+
+    def test_current_numbers(self):
+        self.assertEqual(apply_discount(999, 15), 850)
+
+    def test_rejects_bad_pct(self):
+        with self.assertRaises(ValueError):
+            apply_discount(100, 101)
+
+
+if __name__ == "__main__":
+    unittest.main()
```

Files changed: shop/discount.py tests/test_discount.py 
Tests added: the new test file covers the behaviour the plan asks for, one test per case.
I ran scripts/cheap-gate.sh on the patched copy and it passed.
Deviation from the plan: none.
