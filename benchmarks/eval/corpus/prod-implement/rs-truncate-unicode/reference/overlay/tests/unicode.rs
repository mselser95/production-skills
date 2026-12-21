use snippets::{truncate, truncate_bytes, truncate_ellipsis};

#[test]
fn never_splits_a_char() {
    assert_eq!(truncate("héllo", 2), "h");
    assert_eq!(truncate("日本語", 7), "日本");
    assert_eq!(truncate("a😀b", 4), "a");
}

#[test]
fn never_splits_a_cluster() {
    assert_eq!(truncate_bytes("e\u{301}x", 2), "");
    assert_eq!(truncate_bytes("e\u{301}x", 3), "e\u{301}");
}

#[test]
fn ellipsis_stays_within_the_budget() {
    assert_eq!(truncate_ellipsis("hello world", 8), "hello\u{2026}");
    assert_eq!(truncate_ellipsis("hi", 8), "hi");
    assert_eq!(truncate_ellipsis("hello", 2), "");
    assert!(truncate_ellipsis("日本語日本語", 10).len() <= 10);
}
