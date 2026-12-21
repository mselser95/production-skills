use ledger::{ChargeError, Ledger};

#[test]
fn charge_debits_and_numbers_receipts() {
    let l = Ledger::new();
    l.open("acme", 1000);
    let r1 = l.charge("acme", 250).unwrap();
    let r2 = l.charge("acme", 100).unwrap();
    assert_eq!((r1.id, r1.balance_after), (1, 750));
    assert_eq!((r2.id, r2.balance_after), (2, 650));
    assert_eq!(l.balance("acme"), Some(650));
}

#[test]
fn charge_refuses_overdraft_and_unknown_account() {
    let l = Ledger::new();
    l.open("acme", 100);
    assert_eq!(l.charge("acme", 101), Err(ChargeError::Insufficient { balance: 100 }));
    assert_eq!(l.charge("nobody", 1), Err(ChargeError::UnknownAccount));
    assert_eq!(l.balance("acme"), Some(100));
}
