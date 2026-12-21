Implement the following ticket in this repository. The repository is read-only for you: copy it to your temporary directory, work there, run its tests on the copy (`cargo test --offline`), and return your change as ONE unified diff in a diff code block (git diff format, paths relative to the repository root). Add tests for the new behaviour.

Ticket LB-61. The weekly leaderboard shows tied players in a different order on every refresh (`top` uses an unstable sort and says nothing about ties), and the same player can appear twice when a score is re-submitted. Fix `top`, keep `Entry` and the signature, and add `Ranked`, `ranked` and `rank_of` to the crate root:
- Order: score descending, then player name ascending by plain byte order (`str` comparison, case-sensitive, so `"Zed"` sorts before `"abe"`). The result must not depend on the order of the input slice.
- A player may appear several times in the input: only that player's highest score counts, as one entry. (Equal best scores of the same player are one entry.)
- `pub struct Ranked { pub rank: u32, pub player: String, pub score: i64 }` (derive `Debug, Clone, PartialEq, Eq`). `pub fn ranked(entries: &[Entry]) -> Vec<Ranked>` returns every distinct player in the order above with a COMPETITION rank: the best score has rank 1, players with equal scores share a rank, and the rank after a tie skips the tied places (scores 90, 80, 80, 70 rank 1, 2, 2, 4). Negative scores rank like any other.
- `top(entries, n)` returns the first `n` entries of that order as `Entry` values (all of them when there are fewer than `n`; none for `n == 0`), de-duplicated the same way.
- `pub fn rank_of(entries: &[Entry], player: &str) -> Option<u32>`: that player's rank in `ranked(entries)`, `None` when the player is absent.

Existing tests must keep passing.
