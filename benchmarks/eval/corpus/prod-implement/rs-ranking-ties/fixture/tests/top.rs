use board::{top, Entry};

fn e(p: &str, s: i64) -> Entry {
    Entry { player: p.to_string(), score: s }
}

#[test]
fn top_orders_by_score() {
    let got = top(&[e("a", 1), e("b", 9), e("c", 5)], 2);
    assert_eq!(got, vec![e("b", 9), e("c", 5)]);
}
