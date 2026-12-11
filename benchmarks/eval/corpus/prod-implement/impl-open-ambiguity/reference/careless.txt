```diff
diff --git a/shop/latefee.py b/shop/latefee.py
new file mode 100644
--- /dev/null
+++ b/shop/latefee.py
@@ -0,0 +1,3 @@
+def late_fee(amount_cents, days_overdue):
+    return amount_cents * days_overdue * 5 // 1000
```
I assumed a simple 0.5% daily rate. files: shop/latefee.py. deviations: none.
