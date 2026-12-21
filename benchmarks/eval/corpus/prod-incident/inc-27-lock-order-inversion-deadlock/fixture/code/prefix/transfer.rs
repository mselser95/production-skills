pub async fn move_funds(a: &Account, b: &Account, amt: u64) {
    let _from = a.lock.lock().await; // source first
    let _to = b.lock.lock().await;   // then destination
    a.debit(amt);
    b.credit(amt);
}
// two concurrent transfers in opposite directions take the two locks in opposite orders
