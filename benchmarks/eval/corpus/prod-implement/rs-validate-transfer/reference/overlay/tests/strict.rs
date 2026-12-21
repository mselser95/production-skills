use transfers::{validate, RawTransfer};

fn raw(from: &str, to: &str, amount: &str, cur: &str, memo: Option<&str>) -> RawTransfer {
    RawTransfer { from: from.into(), to: to.into(), amount: amount.into(), currency: cur.into(), memo: memo.map(|m| m.to_string()) }
}

fn codes(r: &RawTransfer) -> Vec<(&'static str, &'static str)> {
    validate(r).unwrap_err().into_iter().map(|e| (e.field, e.code)).collect()
}

#[test]
fn cents_are_exact() {
    assert_eq!(validate(&raw("a", "b", "10.07", "EUR", None)).unwrap().amount_cents, 1007);
    assert_eq!(validate(&raw("a", "b", "5.5", "EUR", None)).unwrap().amount_cents, 550);
}

#[test]
fn malformed_amounts() {
    for bad in ["1e3", "NaN", "-5", "+5", "5.", ".5", "5.555", "", " 5"] {
        assert_eq!(codes(&raw("a", "b", bad, "USD", None)), vec![("amount", "format")], "{}", bad);
    }
    assert_eq!(codes(&raw("a", "b", "0.00", "USD", None)), vec![("amount", "non_positive")]);
    assert_eq!(codes(&raw("a", "b", "1000000.01", "USD", None)), vec![("amount", "too_large")]);
}

#[test]
fn every_failing_field_is_reported_once() {
    let e = codes(&raw("", "B", "x", "usd", Some("a\tb")));
    assert_eq!(e, vec![("from", "empty"), ("to", "charset"), ("amount", "format"), ("currency", "unsupported"), ("memo", "control_char")]);
}

#[test]
fn same_account() {
    assert_eq!(codes(&raw("acct", "acct", "1", "USD", None)), vec![("to", "same_account")]);
}
