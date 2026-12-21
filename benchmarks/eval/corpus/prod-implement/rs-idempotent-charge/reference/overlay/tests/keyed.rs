use ledger::{ChargeError, KeyError, Ledger};

#[test]
fn retry_with_same_key_debits_once() {
    let l = Ledger::new();
    l.open("acme", 1000);
    let a = l.charge_with_key("k1", "acme", 300).unwrap();
    let b = l.charge_with_key("k1", "acme", 300).unwrap();
    assert_eq!(a, b);
    assert_eq!(l.balance("acme"), Some(700));
}

#[test]
fn same_key_other_amount_is_reuse() {
    let l = Ledger::new();
    l.open("acme", 1000);
    l.charge_with_key("k1", "acme", 300).unwrap();
    assert_eq!(l.charge_with_key("k1", "acme", 301), Err(KeyError::KeyReused));
    assert_eq!(l.balance("acme"), Some(700));
}

#[test]
fn failures_are_not_remembered() {
    let l = Ledger::new();
    l.open("acme", 100);
    assert_eq!(l.charge_with_key("k", "acme", 150), Err(KeyError::Charge(ChargeError::Insufficient { balance: 100 })));
    l.open("acme", 500);
    assert!(l.charge_with_key("k", "acme", 150).is_ok());
}

#[test]
fn empty_key_refused() {
    let l = Ledger::new();
    l.open("acme", 100);
    assert_eq!(l.charge_with_key("", "acme", 1), Err(KeyError::EmptyKey));
    assert_eq!(l.balance("acme"), Some(100));
}
