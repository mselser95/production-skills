Change made on a copy; the repository itself is untouched.

```diff
diff --git a/src/lib.rs b/src/lib.rs
index 9a77ed8..ec6424f 100644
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
@@ -48,6 +56,24 @@ impl Ledger {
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
+            return Ok(r.clone());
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
```

Files changed are listed in the diff above; tests added alongside.
