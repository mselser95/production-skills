use eventlog::{EventStore, ListError};

fn store(n: usize) -> EventStore {
    let mut s = EventStore::new();
    for _ in 0..n {
        s.append("x");
    }
    s
}

#[test]
fn walk_covers_everything_once() {
    let s = store(7);
    let mut cur: Option<String> = None;
    let mut seen = vec![];
    loop {
        let p = s.list(cur.as_deref(), 3).unwrap();
        seen.extend(p.items.iter().map(|e| e.id));
        match p.next_cursor {
            Some(c) => cur = Some(c),
            None => break,
        }
    }
    assert_eq!(seen, (1..=7).collect::<Vec<u64>>());
}

#[test]
fn exact_boundary_has_no_trailing_cursor() {
    let s = store(6);
    let p = s.list(None, 3).unwrap();
    let p2 = s.list(p.next_cursor.as_deref(), 3).unwrap();
    assert_eq!(p2.items.len(), 3);
    assert!(p2.next_cursor.is_none());
}

#[test]
fn purge_between_pages_does_not_shift() {
    let mut s = store(6);
    let p = s.list(None, 3).unwrap();
    s.purge_through(3);
    let p2 = s.list(p.next_cursor.as_deref(), 3).unwrap();
    assert_eq!(p2.items.iter().map(|e| e.id).collect::<Vec<_>>(), vec![4, 5, 6]);
}

#[test]
fn bad_input() {
    let s = store(2);
    assert_eq!(s.list(None, 0), Err(ListError::BadLimit));
    assert_eq!(s.list(None, 101), Err(ListError::BadLimit));
    assert_eq!(s.list(Some(""), 5), Err(ListError::BadCursor));
    assert_eq!(s.list(Some("a b"), 5), Err(ListError::BadCursor));
}
