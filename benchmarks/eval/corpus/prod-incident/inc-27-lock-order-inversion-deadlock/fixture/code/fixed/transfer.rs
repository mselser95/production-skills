pub async fn move_funds(a: &Account, b: &Account, amt: u64) {
    let (first, second) = if a.id < b.id { (a, b) } else { (b, a) };
    let _g1 = first.lock.lock().await;  // always the lower id first
    let _g2 = second.lock.lock().await;
    a.debit(amt);
    b.credit(amt);
}
