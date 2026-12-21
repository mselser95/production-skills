//! In-memory account ledger behind the payments API.
use std::collections::HashMap;
use std::sync::Mutex;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Receipt {
    pub id: u64,
    pub account: String,
    pub amount_cents: u64,
    pub balance_after: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ChargeError {
    UnknownAccount,
    Insufficient { balance: u64 },
}

struct State {
    balances: HashMap<String, u64>,
    next_id: u64,
}

pub struct Ledger {
    inner: Mutex<State>,
}

impl Default for Ledger {
    fn default() -> Self {
        Self::new()
    }
}

impl Ledger {
    pub fn new() -> Self {
        Ledger { inner: Mutex::new(State { balances: HashMap::new(), next_id: 1 }) }
    }

    /// Creates `account` with an opening balance (replaces an existing one).
    pub fn open(&self, account: &str, balance_cents: u64) {
        self.inner.lock().unwrap().balances.insert(account.to_string(), balance_cents);
    }

    pub fn balance(&self, account: &str) -> Option<u64> {
        self.inner.lock().unwrap().balances.get(account).copied()
    }

    /// Debits `amount_cents` from `account`.
    pub fn charge(&self, account: &str, amount_cents: u64) -> Result<Receipt, ChargeError> {
        let mut st = self.inner.lock().unwrap();
        let bal = *st.balances.get(account).ok_or(ChargeError::UnknownAccount)?;
        if bal < amount_cents {
            return Err(ChargeError::Insufficient { balance: bal });
        }
        let after = bal - amount_cents;
        st.balances.insert(account.to_string(), after);
        let id = st.next_id;
        st.next_id += 1;
        Ok(Receipt { id, account: account.to_string(), amount_cents, balance_after: after })
    }
}
