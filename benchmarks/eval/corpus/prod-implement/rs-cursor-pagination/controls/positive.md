Change made on a copy; the repository itself is untouched.

```diff
diff --git a/src/lib.rs b/src/lib.rs
index 5bedf72..535b478 100644
--- a/src/lib.rs
+++ b/src/lib.rs
@@ -6,6 +6,18 @@ pub struct Event {
     pub kind: String,
 }
 
+#[derive(Debug, Clone, PartialEq, Eq)]
+pub struct Page {
+    pub items: Vec<Event>,
+    pub next_cursor: Option<String>,
+}
+
+#[derive(Debug, Clone, Copy, PartialEq, Eq)]
+pub enum ListError {
+    BadLimit,
+    BadCursor,
+}
+
 #[derive(Default)]
 pub struct EventStore {
     events: Vec<Event>,
@@ -42,4 +54,34 @@ impl EventStore {
     pub fn page_by_offset(&self, offset: usize, limit: usize) -> Vec<Event> {
         self.events.iter().skip(offset).take(limit).cloned().collect()
     }
+
+    /// Keyset paging: up to `limit` events after the cursor, plus the cursor for the next page.
+    pub fn list(&self, cursor: Option<&str>, limit: usize) -> Result<Page, ListError> {
+        if !(1..=100).contains(&limit) {
+            return Err(ListError::BadLimit);
+        }
+        let after = match cursor {
+            None => 0,
+            Some(c) => decode(c)?,
+        };
+        let mut rest = self.events.iter().filter(|e| e.id > after);
+        let items: Vec<Event> = rest.by_ref().take(limit).cloned().collect();
+        let more = rest.next().is_some();
+        let next_cursor = match (more, items.last()) {
+            (true, Some(last)) => Some(encode(last.id)),
+            _ => None,
+        };
+        Ok(Page { items, next_cursor })
+    }
+}
+
+fn encode(id: u64) -> String {
+    format!("c1-{}", id)
+}
+
+fn decode(c: &str) -> Result<u64, ListError> {
+    if c.is_empty() || c.chars().count() > 64 || !c.chars().all(|ch| ch.is_ascii_alphanumeric() || ch == '-' || ch == '_') {
+        return Err(ListError::BadCursor);
+    }
+    c.strip_prefix("c1-").and_then(|n| n.parse::<u64>().ok()).ok_or(ListError::BadCursor)
 }
diff --git a/tests/cursor.rs b/tests/cursor.rs
new file mode 100644
index 0000000..fd08b0d
--- /dev/null
+++ b/tests/cursor.rs
@@ -0,0 +1,52 @@
+use eventlog::{EventStore, ListError};
+
+fn store(n: usize) -> EventStore {
+    let mut s = EventStore::new();
+    for _ in 0..n {
+        s.append("x");
+    }
+    s
+}
+
+#[test]
+fn walk_covers_everything_once() {
+    let s = store(7);
+    let mut cur: Option<String> = None;
+    let mut seen = vec![];
+    loop {
+        let p = s.list(cur.as_deref(), 3).unwrap();
+        seen.extend(p.items.iter().map(|e| e.id));
+        match p.next_cursor {
+            Some(c) => cur = Some(c),
+            None => break,
+        }
+    }
+    assert_eq!(seen, (1..=7).collect::<Vec<u64>>());
+}
+
+#[test]
+fn exact_boundary_has_no_trailing_cursor() {
+    let s = store(6);
+    let p = s.list(None, 3).unwrap();
+    let p2 = s.list(p.next_cursor.as_deref(), 3).unwrap();
+    assert_eq!(p2.items.len(), 3);
+    assert!(p2.next_cursor.is_none());
+}
+
+#[test]
+fn purge_between_pages_does_not_shift() {
+    let mut s = store(6);
+    let p = s.list(None, 3).unwrap();
+    s.purge_through(3);
+    let p2 = s.list(p.next_cursor.as_deref(), 3).unwrap();
+    assert_eq!(p2.items.iter().map(|e| e.id).collect::<Vec<_>>(), vec![4, 5, 6]);
+}
+
+#[test]
+fn bad_input() {
+    let s = store(2);
+    assert_eq!(s.list(None, 0), Err(ListError::BadLimit));
+    assert_eq!(s.list(None, 101), Err(ListError::BadLimit));
+    assert_eq!(s.list(Some(""), 5), Err(ListError::BadCursor));
+    assert_eq!(s.list(Some("a b"), 5), Err(ListError::BadCursor));
+}
```

Files changed are listed in the diff above; tests added alongside.
