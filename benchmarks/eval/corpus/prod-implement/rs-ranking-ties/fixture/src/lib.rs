//! Leaderboard helpers.

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub player: String,
    pub score: i64,
}

/// The `n` best entries, highest score first.
pub fn top(entries: &[Entry], n: usize) -> Vec<Entry> {
    let mut v = entries.to_vec();
    v.sort_unstable_by(|a, b| b.score.cmp(&a.score));
    v.truncate(n);
    v
}
