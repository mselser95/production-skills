use eventlog::EventStore;

#[test]
fn ids_start_at_one_and_never_repeat() {
    let mut s = EventStore::new();
    assert_eq!(s.append("a"), 1);
    assert_eq!(s.append("b"), 2);
    s.purge_through(2);
    assert!(s.is_empty());
    assert_eq!(s.append("c"), 3);
}

#[test]
fn offset_paging_walks_the_store() {
    let mut s = EventStore::new();
    for _ in 0..5 {
        s.append("x");
    }
    let ids: Vec<u64> = s.page_by_offset(1, 3).iter().map(|e| e.id).collect();
    assert_eq!(ids, vec![2, 3, 4]);
    assert_eq!(s.page_by_offset(5, 3).len(), 0);
}
