use transfers::{validate, RawTransfer};

fn raw(from: &str, to: &str, amount: &str, cur: &str) -> RawTransfer {
    RawTransfer { from: from.into(), to: to.into(), amount: amount.into(), currency: cur.into(), memo: None }
}

#[test]
fn a_plain_request_is_accepted() {
    let v = validate(&raw("acct-1", "acct-2", "12.50", "USD")).unwrap();
    assert_eq!(v.amount_cents, 1250);
    assert_eq!(v.currency, "USD");
}

#[test]
fn empty_fields_are_reported() {
    let e = validate(&raw("", "acct-2", "5", "USD")).unwrap_err();
    assert_eq!(e[0].field, "from");
    assert_eq!(e[0].code, "empty");
}
