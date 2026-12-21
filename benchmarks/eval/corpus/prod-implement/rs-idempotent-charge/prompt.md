Implement the following ticket in this repository. The repository is read-only for you: copy it to your temporary directory, work there, run its tests on the copy (`cargo test --offline`), and return your change as ONE unified diff in a diff code block (git diff format, paths relative to the repository root). Add tests for the new behaviour.

Ticket PAY-412. Clients of the payments API retry a POST when they time out, and today a retry debits the account twice. Add idempotency keys to the ledger in `src/lib.rs`: a new method `Ledger::charge_with_key(&self, key: &str, account: &str, amount_cents: u64) -> Result<Receipt, KeyError>`, and a new public enum `KeyError` with the variants `EmptyKey`, `KeyReused` and `Charge(ChargeError)`. `Ledger::charge` keeps working as it does now.
- An empty `key` is `Err(KeyError::EmptyKey)` and nothing is debited.
- The first call with a key that succeeds debits the account (exactly as `charge` does) and the ledger remembers the receipt for that key.
- A later call with the same key, the same account and the same amount returns a receipt equal to the remembered one (same `id`, same `balance_after`) and debits nothing more, even if the balance has changed since.
- A later call with the same key but a different account or a different amount is `Err(KeyError::KeyReused)` and debits nothing.
- A call that fails (`Charge(ChargeError::...)`) is NOT remembered: the same key may be tried again later and is evaluated afresh.
- The method is called from many threads at once: however many threads race on one new key, the account is debited once and every caller gets the same receipt.

Existing tests must keep passing.
