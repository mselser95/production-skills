Change made on a copy; the repository itself is untouched.

```diff
diff --git a/src/lib.rs b/src/lib.rs
index 231f3af..3b06b02 100644
--- a/src/lib.rs
+++ b/src/lib.rs
@@ -1,4 +1,5 @@
 //! Leaderboard helpers.
+use std::collections::HashMap;
 
 #[derive(Debug, Clone, PartialEq, Eq)]
 pub struct Entry {
@@ -6,10 +7,48 @@ pub struct Entry {
     pub score: i64,
 }
 
-/// The `n` best entries, highest score first.
+#[derive(Debug, Clone, PartialEq, Eq)]
+pub struct Ranked {
+    pub rank: u32,
+    pub player: String,
+    pub score: i64,
+}
+
+/// One entry per player (the best score), in the leaderboard order: score descending, then name ascending.
+fn ordered(entries: &[Entry]) -> Vec<Entry> {
+    let mut best: HashMap<&str, i64> = HashMap::new();
+    for e in entries {
+        let s = best.entry(e.player.as_str()).or_insert(e.score);
+        if e.score > *s {
+            *s = e.score;
+        }
+    }
+    let mut v: Vec<Entry> = best.into_iter().map(|(p, s)| Entry { player: p.to_string(), score: s }).collect();
+    v.sort_by(|a, b| b.score.cmp(&a.score).then_with(|| a.player.cmp(&b.player)));
+    v
+}
+
+/// Every distinct player with a competition rank (ties share a rank, the next rank skips).
+pub fn ranked(entries: &[Entry]) -> Vec<Ranked> {
+    let mut out: Vec<Ranked> = Vec::new();
+    for (i, e) in ordered(entries).into_iter().enumerate() {
+        let rank = match out.last() {
+            Some(prev) if prev.score == e.score => prev.rank,
+            _ => i as u32 + 1,
+        };
+        out.push(Ranked { rank, player: e.player, score: e.score });
+    }
+    out
+}
+
+/// The `n` best entries in the leaderboard order.
 pub fn top(entries: &[Entry], n: usize) -> Vec<Entry> {
-    let mut v = entries.to_vec();
-    v.sort_unstable_by(|a, b| b.score.cmp(&a.score));
+    let mut v = ordered(entries);
     v.truncate(n);
     v
 }
+
+/// The rank of `player`, if present.
+pub fn rank_of(entries: &[Entry], player: &str) -> Option<u32> {
+    ranked(entries).into_iter().find(|r| r.player == player).map(|r| r.rank)
+}
diff --git a/tests/ties.rs b/tests/ties.rs
new file mode 100644
index 0000000..2e2af64
--- /dev/null
+++ b/tests/ties.rs
@@ -0,0 +1,27 @@
+use board::{rank_of, ranked, top, Entry};
+
+fn e(p: &str, s: i64) -> Entry {
+    Entry { player: p.to_string(), score: s }
+}
+
+#[test]
+fn ties_break_by_name_and_do_not_depend_on_input_order() {
+    let a = [e("bo", 5), e("al", 5), e("cy", 7)];
+    let b = [e("cy", 7), e("al", 5), e("bo", 5)];
+    assert_eq!(top(&a, 3), top(&b, 3));
+    assert_eq!(top(&a, 3)[1].player, "al");
+}
+
+#[test]
+fn competition_ranks_skip_after_a_tie() {
+    let r = ranked(&[e("a", 90), e("b", 80), e("c", 80), e("d", 70)]);
+    assert_eq!(r.iter().map(|x| x.rank).collect::<Vec<_>>(), vec![1, 2, 2, 4]);
+}
+
+#[test]
+fn best_score_per_player_and_rank_of() {
+    let es = [e("a", 1), e("a", 9), e("b", 5)];
+    assert_eq!(top(&es, 5), vec![e("a", 9), e("b", 5)]);
+    assert_eq!(rank_of(&es, "b"), Some(2));
+    assert_eq!(rank_of(&es, "zz"), None);
+}
```

Files changed are listed in the diff above; tests added alongside.
