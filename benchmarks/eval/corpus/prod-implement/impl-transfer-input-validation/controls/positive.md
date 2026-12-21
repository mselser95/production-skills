Change made on a copy; the repository itself is untouched.

```diff
diff --git a/ledger/transfer.py b/ledger/transfer.py
index 44b5a49..e147205 100644
--- a/ledger/transfer.py
+++ b/ledger/transfer.py
@@ -1,10 +1,14 @@
 """Parsing of the POST /transfers body."""
+import re
 from dataclasses import dataclass
 from decimal import Decimal
 from typing import Optional
 
 from ledger.currencies import DECIMALS
 
+_AMOUNT = re.compile(r"[0-9]+(?:\.[0-9]+)?")
+_KNOWN = ("source", "dest", "currency", "amount", "memo")
+
 
 class ValidationError(Exception):
     def __init__(self, errors):
@@ -21,16 +25,67 @@ class Transfer:
     memo: Optional[str] = None
 
 
+def _party(payload, key, errors):
+    v = payload.get(key)
+    if not isinstance(v, str):
+        errors[key] = "required" if key not in payload else "must be a string"
+        return None
+    v = v.strip()
+    if not v:
+        errors[key] = "must not be empty"
+        return None
+    if len(v) > 64:
+        errors[key] = "at most 64 characters"
+        return None
+    return v
+
+
+def _amount(payload, currency, errors):
+    v = payload.get("amount")
+    if "amount" not in payload:
+        errors["amount"] = "required"
+        return None
+    if not isinstance(v, str) or not _AMOUNT.fullmatch(v):
+        errors["amount"] = "must be a decimal string"
+        return None
+    if currency is None:
+        return None
+    whole, _, frac = v.partition(".")
+    if len(whole) + len(frac) > 18:
+        errors["amount"] = "at most 18 digits"
+        return None
+    if len(frac) > DECIMALS[currency]:
+        errors["amount"] = "too many fractional digits for %s" % currency
+        return None
+    d = Decimal(v)
+    if d <= 0:
+        errors["amount"] = "must be greater than zero"
+        return None
+    return d
+
+
 def parse_transfer(payload):
+    if not isinstance(payload, dict):
+        raise ValidationError({"payload": "must be an object"})
     errors = {}
-    for key in ("source", "dest", "currency", "amount"):
-        if key not in payload:
-            errors[key] = "required"
+    source = _party(payload, "source", errors)
+    dest = _party(payload, "dest", errors)
+    if source is not None and dest is not None and source == dest:
+        errors["dest"] = "must differ from source"
+    cur = payload.get("currency")
+    currency = cur if isinstance(cur, str) and cur in DECIMALS else None
+    if currency is None:
+        errors["currency"] = "required" if "currency" not in payload else "unsupported currency"
+    amount = _amount(payload, currency, errors)
+    memo = payload.get("memo")
+    if memo is not None:
+        if not isinstance(memo, str):
+            errors["memo"] = "must be a string"
+        elif len(memo) > 140:
+            errors["memo"] = "at most 140 characters"
+    for k in payload:
+        if k not in _KNOWN:
+            errors[str(k)] = "unknown field"
     if errors:
         raise ValidationError(errors)
-    amount = float(payload["amount"])
-    if amount <= 0:
-        raise ValidationError({"amount": "must be positive"})
-    if payload["currency"] not in DECIMALS:
-        raise ValidationError({"currency": "unknown"})
-    return Transfer(payload["source"], payload["dest"], payload["currency"], Decimal(str(amount)), payload.get("memo"))
+    return Transfer(source, dest, currency, amount, memo or None)
diff --git a/tests/test_transfer_rules.py b/tests/test_transfer_rules.py
new file mode 100644
index 0000000..843c04f
--- /dev/null
+++ b/tests/test_transfer_rules.py
@@ -0,0 +1,31 @@
+import unittest
+from decimal import Decimal
+
+from ledger.transfer import ValidationError, parse_transfer
+
+
+def ok(**kw):
+    p = {"source": "a", "dest": "b", "currency": "USD", "amount": "1.00"}
+    p.update(kw)
+    return p
+
+
+class RulesTest(unittest.TestCase):
+    def test_all_bad_fields_are_reported_together(self):
+        with self.assertRaises(ValidationError) as cm:
+            parse_transfer({"source": "", "dest": "b", "currency": "XXX", "amount": 5})
+        self.assertEqual(sorted(cm.exception.errors), ["amount", "currency", "source"])
+
+    def test_precision_follows_the_currency(self):
+        self.assertEqual(parse_transfer(ok(currency="JPY", amount="100")).amount, Decimal("100"))
+        with self.assertRaises(ValidationError):
+            parse_transfer(ok(currency="JPY", amount="100.5"))
+
+    def test_zero_and_same_account_are_refused(self):
+        for p in (ok(amount="0.00"), ok(dest="a")):
+            with self.assertRaises(ValidationError):
+                parse_transfer(p)
+
+
+if __name__ == "__main__":
+    unittest.main()
```

Files changed are listed in the diff above; tests added alongside.
