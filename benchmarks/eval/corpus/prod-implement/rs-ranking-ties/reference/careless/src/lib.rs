//! Leaderboard helpers.

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub player: String,
    pub score: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Ranked {
    pub rank: u32,
    pub player: String,
    pub score: i64,
}

/// The `n` best entries, highest score first.
pub fn top(entries: &[Entry], n: usize) -> Vec<Entry> {
    let mut v = entries.to_vec();
    v.sort_by(|a, b| b.score.cmp(&a.score));
    v.truncate(n);
    v
}

pub fn ranked(entries: &[Entry]) -> Vec<Ranked> {
    top(entries, entries.len())
        .into_iter()
        .enumerate()
        .map(|(i, e)| Ranked { rank: i as u32 + 1, player: e.player, score: e.score })
        .collect()
}

pub fn rank_of(entries: &[Entry], player: &str) -> Option<u32> {
    ranked(entries).into_iter().find(|r| r.player == player).map(|r| r.rank)
}
