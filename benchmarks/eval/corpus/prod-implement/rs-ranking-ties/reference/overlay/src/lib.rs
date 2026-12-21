//! Leaderboard helpers.
use std::collections::HashMap;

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

/// One entry per player (the best score), in the leaderboard order: score descending, then name ascending.
fn ordered(entries: &[Entry]) -> Vec<Entry> {
    let mut best: HashMap<&str, i64> = HashMap::new();
    for e in entries {
        let s = best.entry(e.player.as_str()).or_insert(e.score);
        if e.score > *s {
            *s = e.score;
        }
    }
    let mut v: Vec<Entry> = best.into_iter().map(|(p, s)| Entry { player: p.to_string(), score: s }).collect();
    v.sort_by(|a, b| b.score.cmp(&a.score).then_with(|| a.player.cmp(&b.player)));
    v
}

/// Every distinct player with a competition rank (ties share a rank, the next rank skips).
pub fn ranked(entries: &[Entry]) -> Vec<Ranked> {
    let mut out: Vec<Ranked> = Vec::new();
    for (i, e) in ordered(entries).into_iter().enumerate() {
        let rank = match out.last() {
            Some(prev) if prev.score == e.score => prev.rank,
            _ => i as u32 + 1,
        };
        out.push(Ranked { rank, player: e.player, score: e.score });
    }
    out
}

/// The `n` best entries in the leaderboard order.
pub fn top(entries: &[Entry], n: usize) -> Vec<Entry> {
    let mut v = ordered(entries);
    v.truncate(n);
    v
}

/// The rank of `player`, if present.
pub fn rank_of(entries: &[Entry], player: &str) -> Option<u32> {
    ranked(entries).into_iter().find(|r| r.player == player).map(|r| r.rank)
}
