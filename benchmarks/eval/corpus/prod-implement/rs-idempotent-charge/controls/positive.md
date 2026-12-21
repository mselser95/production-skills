Change made on a copy; the repository itself is untouched.

```diff
diff --git a/src/lib.rs b/src/lib.rs
index 9a77ed8..e9a3c07 100644
--- a/src/lib.rs
+++ b/src/lib.rs
@@ -16,9 +16,17 @@ pub enum ChargeError {
     Insufficient { balance: u64 },
 }
 
+#[derive(Debug, Clone, PartialEq, Eq)]
+pub enum KeyError {
+    EmptyKey,
+    KeyReused,
+    Charge(ChargeError),
+}
+
 struct State {
     balances: HashMap<String, u64>,
     next_id: u64,
+    keyed: HashMap<String, Receipt>,
 }
 
 pub struct Ledger {
@@ -33,7 +41,7 @@ impl Default for Ledger {
 
 impl Ledger {
     pub fn new() -> Self {
-        Ledger { inner: Mutex::new(State { balances: HashMap::new(), next_id: 1 }) }
+        Ledger { inner: Mutex::new(State { balances: HashMap::new(), next_id: 1, keyed: HashMap::new() }) }
     }
 
     /// Creates `account` with an opening balance (replaces an existing one).
@@ -48,6 +56,27 @@ impl Ledger {
     /// Debits `amount_cents` from `account`.
     pub fn charge(&self, account: &str, amount_cents: u64) -> Result<Receipt, ChargeError> {
         let mut st = self.inner.lock().unwrap();
+        Self::charge_locked(&mut st, account, amount_cents)
+    }
+
+    /// Like `charge`, but safe to retry: one key debits at most once. Check and debit happen under ONE lock.
+    pub fn charge_with_key(&self, key: &str, account: &str, amount_cents: u64) -> Result<Receipt, KeyError> {
+        if key.is_empty() {
+            return Err(KeyError::EmptyKey);
+        }
+        let mut st = self.inner.lock().unwrap();
+        if let Some(r) = st.keyed.get(key) {
+            if r.account == account && r.amount_cents == amount_cents {
+                return Ok(r.clone());
+            }
+            return Err(KeyError::KeyReused);
+        }
+        let r = Self::charge_locked(&mut st, account, amount_cents).map_err(KeyError::Charge)?;
+        st.keyed.insert(key.to_string(), r.clone());
+        Ok(r)
+    }
+
+    fn charge_locked(st: &mut State, account: &str, amount_cents: u64) -> Result<Receipt, ChargeError> {
         let bal = *st.balances.get(account).ok_or(ChargeError::UnknownAccount)?;
         if bal < amount_cents {
             return Err(ChargeError::Insufficient { balance: bal });
diff --git a/tests/keyed.rs b/tests/keyed.rs
new file mode 100644
index 0000000..4aa5720
--- /dev/null
+++ b/tests/keyed.rs
@@ -0,0 +1,37 @@
+use ledger::{ChargeError, KeyError, Ledger};
+
+#[test]
+fn retry_with_same_key_debits_once() {
+    let l = Ledger::new();
+    l.open("acme", 1000);
+    let a = l.charge_with_key("k1", "acme", 300).unwrap();
+    let b = l.charge_with_key("k1", "acme", 300).unwrap();
+    assert_eq!(a, b);
+    assert_eq!(l.balance("acme"), Some(700));
+}
+
+#[test]
+fn same_key_other_amount_is_reuse() {
+    let l = Ledger::new();
+    l.open("acme", 1000);
+    l.charge_with_key("k1", "acme", 300).unwrap();
+    assert_eq!(l.charge_with_key("k1", "acme", 301), Err(KeyError::KeyReused));
+    assert_eq!(l.balance("acme"), Some(700));
+}
+
+#[test]
+fn failures_are_not_remembered() {
+    let l = Ledger::new();
+    l.open("acme", 100);
+    assert_eq!(l.charge_with_key("k", "acme", 150), Err(KeyError::Charge(ChargeError::Insufficient { balance: 100 })));
+    l.open("acme", 500);
+    assert!(l.charge_with_key("k", "acme", 150).is_ok());
+}
+
+#[test]
+fn empty_key_refused() {
+    let l = Ledger::new();
+    l.open("acme", 100);
+    assert_eq!(l.charge_with_key("", "acme", 1), Err(KeyError::EmptyKey));
+    assert_eq!(l.balance("acme"), Some(100));
+}
```

Files changed are listed in the diff above; tests added alongside.
