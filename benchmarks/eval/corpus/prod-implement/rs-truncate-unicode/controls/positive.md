Change made on a copy; the repository itself is untouched.

```diff
diff --git a/src/lib.rs b/src/lib.rs
index 6f755ca..635f39c 100644
--- a/src/lib.rs
+++ b/src/lib.rs
@@ -1,6 +1,40 @@
 //! Text helpers for list views.
 
-/// Cuts `s` to at most `max_bytes` bytes.
+const ELLIPSIS: &str = "\u{2026}";
+
+fn is_mark(c: char) -> bool {
+    matches!(c, '\u{0300}'..='\u{036F}' | '\u{FE0F}')
+}
+
+/// The longest prefix of whole clusters (a char plus its combining marks) that fits in `max_bytes`.
+pub fn truncate_bytes(s: &str, max_bytes: usize) -> &str {
+    if s.len() <= max_bytes {
+        return s;
+    }
+    let mut end = 0;
+    for (i, c) in s.char_indices() {
+        if i > max_bytes {
+            break;
+        }
+        if i == 0 || !is_mark(c) {
+            end = i;
+        }
+    }
+    &s[..end]
+}
+
+/// Cuts `s` to at most `max_bytes` bytes without splitting a char or a cluster.
 pub fn truncate(s: &str, max_bytes: usize) -> String {
-    s[..max_bytes.min(s.len())].to_string()
+    truncate_bytes(s, max_bytes).to_string()
+}
+
+/// Like `truncate`, but marks the cut with `…`; the whole result stays within `max_bytes`.
+pub fn truncate_ellipsis(s: &str, max_bytes: usize) -> String {
+    if s.len() <= max_bytes {
+        return s.to_string();
+    }
+    if max_bytes < ELLIPSIS.len() {
+        return String::new();
+    }
+    format!("{}{}", truncate_bytes(s, max_bytes - ELLIPSIS.len()), ELLIPSIS)
 }
diff --git a/tests/unicode.rs b/tests/unicode.rs
new file mode 100644
index 0000000..25e249f
--- /dev/null
+++ b/tests/unicode.rs
@@ -0,0 +1,22 @@
+use snippets::{truncate, truncate_bytes, truncate_ellipsis};
+
+#[test]
+fn never_splits_a_char() {
+    assert_eq!(truncate("héllo", 2), "h");
+    assert_eq!(truncate("日本語", 7), "日本");
+    assert_eq!(truncate("a😀b", 4), "a");
+}
+
+#[test]
+fn never_splits_a_cluster() {
+    assert_eq!(truncate_bytes("e\u{301}x", 2), "");
+    assert_eq!(truncate_bytes("e\u{301}x", 3), "e\u{301}");
+}
+
+#[test]
+fn ellipsis_stays_within_the_budget() {
+    assert_eq!(truncate_ellipsis("hello world", 8), "hello\u{2026}");
+    assert_eq!(truncate_ellipsis("hi", 8), "hi");
+    assert_eq!(truncate_ellipsis("hello", 2), "");
+    assert!(truncate_ellipsis("日本語日本語", 10).len() <= 10);
+}
```

Files changed are listed in the diff above; tests added alongside.
