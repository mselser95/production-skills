```diff
diff --git a/shop/validate.py b/shop/validate.py
new file mode 100644
--- /dev/null
+++ b/shop/validate.py
@@ -0,0 +1,6 @@
+def parse_qty(s):
+    if not s.strip().isdigit():
+        raise ValueError("bad")
+    n = int(s)
+    return n
```
files: shop/validate.py. tests: none. gate green. deviations: none.
