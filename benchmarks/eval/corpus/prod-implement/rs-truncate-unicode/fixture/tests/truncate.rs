use snippets::truncate;

#[test]
fn ascii_is_cut_at_the_byte_budget() {
    assert_eq!(truncate("hello world", 5), "hello");
    assert_eq!(truncate("hi", 5), "hi");
    assert_eq!(truncate("", 3), "");
}
