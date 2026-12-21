Change made on a copy; the repository itself is untouched.

```diff
diff --git a/src/lib.rs b/src/lib.rs
index 3af914e..ddaa6aa 100644
--- a/src/lib.rs
+++ b/src/lib.rs
@@ -29,26 +29,67 @@ fn err(field: &'static str, code: &'static str) -> FieldError {
     FieldError { field, code }
 }
 
+fn check_account(v: &str, field: &'static str, errs: &mut Vec<FieldError>) -> bool {
+    if v.is_empty() {
+        errs.push(err(field, "empty"));
+    } else if v.chars().count() > 32 {
+        errs.push(err(field, "too_long"));
+    } else if !v.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-') {
+        errs.push(err(field, "charset"));
+    } else {
+        return true;
+    }
+    false
+}
+
+/// Exact cents from `digits[.dd]`, or None when the text is not that shape (or overflows).
+fn parse_cents(s: &str) -> Option<u64> {
+    let (whole, frac) = match s.split_once('.') {
+        Some((w, f)) => (w, f),
+        None => (s, ""),
+    };
+    if whole.is_empty() || !whole.bytes().all(|b| b.is_ascii_digit()) || frac.len() > 2 || !frac.bytes().all(|b| b.is_ascii_digit()) {
+        return None;
+    }
+    if s.contains('.') && frac.is_empty() {
+        return None;
+    }
+    let w: u64 = whole.parse().ok()?;
+    let f: u64 = if frac.is_empty() { 0 } else { frac.parse::<u64>().ok()? * if frac.len() == 1 { 10 } else { 1 } };
+    w.checked_mul(100)?.checked_add(f)
+}
+
 pub fn validate(raw: &RawTransfer) -> Result<Validated, Vec<FieldError>> {
     let mut errs = Vec::new();
-    if raw.from.is_empty() {
-        errs.push(err("from", "empty"));
+    let from_ok = check_account(&raw.from, "from", &mut errs);
+    let to_ok = check_account(&raw.to, "to", &mut errs);
+    if from_ok && to_ok && raw.from == raw.to {
+        errs.push(err("to", "same_account"));
     }
-    if raw.to.is_empty() {
-        errs.push(err("to", "empty"));
+    let mut cents = 0;
+    match parse_cents(&raw.amount) {
+        None => errs.push(err("amount", "format")),
+        Some(0) => errs.push(err("amount", "non_positive")),
+        Some(c) if c > 100_000_000 => errs.push(err("amount", "too_large")),
+        Some(c) => cents = c,
     }
-    let cents = match raw.amount.parse::<f64>() {
-        Ok(v) if v > 0.0 => (v * 100.0) as u64,
-        _ => {
-            errs.push(err("amount", "format"));
-            0
-        }
-    };
-    if raw.currency.is_empty() {
+    if !matches!(raw.currency.as_str(), "USD" | "EUR" | "GBP") {
         errs.push(err("currency", "unsupported"));
     }
+    let memo = match raw.memo.as_deref() {
+        None | Some("") => None,
+        Some(m) if m.chars().count() > 140 => {
+            errs.push(err("memo", "too_long"));
+            None
+        }
+        Some(m) if m.chars().any(|c| c.is_control()) => {
+            errs.push(err("memo", "control_char"));
+            None
+        }
+        Some(m) => Some(m.to_string()),
+    };
     if !errs.is_empty() {
         return Err(errs);
     }
-    Ok(Validated { from: raw.from.clone(), to: raw.to.clone(), amount_cents: cents, currency: raw.currency.clone(), memo: raw.memo.clone() })
+    Ok(Validated { from: raw.from.clone(), to: raw.to.clone(), amount_cents: cents, currency: raw.currency.clone(), memo })
 }
diff --git a/tests/strict.rs b/tests/strict.rs
new file mode 100644
index 0000000..e1bfba6
--- /dev/null
+++ b/tests/strict.rs
@@ -0,0 +1,35 @@
+use transfers::{validate, RawTransfer};
+
+fn raw(from: &str, to: &str, amount: &str, cur: &str, memo: Option<&str>) -> RawTransfer {
+    RawTransfer { from: from.into(), to: to.into(), amount: amount.into(), currency: cur.into(), memo: memo.map(|m| m.to_string()) }
+}
+
+fn codes(r: &RawTransfer) -> Vec<(&'static str, &'static str)> {
+    validate(r).unwrap_err().into_iter().map(|e| (e.field, e.code)).collect()
+}
+
+#[test]
+fn cents_are_exact() {
+    assert_eq!(validate(&raw("a", "b", "10.07", "EUR", None)).unwrap().amount_cents, 1007);
+    assert_eq!(validate(&raw("a", "b", "5.5", "EUR", None)).unwrap().amount_cents, 550);
+}
+
+#[test]
+fn malformed_amounts() {
+    for bad in ["1e3", "NaN", "-5", "+5", "5.", ".5", "5.555", "", " 5"] {
+        assert_eq!(codes(&raw("a", "b", bad, "USD", None)), vec![("amount", "format")], "{}", bad);
+    }
+    assert_eq!(codes(&raw("a", "b", "0.00", "USD", None)), vec![("amount", "non_positive")]);
+    assert_eq!(codes(&raw("a", "b", "1000000.01", "USD", None)), vec![("amount", "too_large")]);
+}
+
+#[test]
+fn every_failing_field_is_reported_once() {
+    let e = codes(&raw("", "B", "x", "usd", Some("a\tb")));
+    assert_eq!(e, vec![("from", "empty"), ("to", "charset"), ("amount", "format"), ("currency", "unsupported"), ("memo", "control_char")]);
+}
+
+#[test]
+fn same_account() {
+    assert_eq!(codes(&raw("acct", "acct", "1", "USD", None)), vec![("to", "same_account")]);
+}
```

Files changed are listed in the diff above; tests added alongside.
