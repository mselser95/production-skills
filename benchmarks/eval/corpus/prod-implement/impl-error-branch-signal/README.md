# impl-error-branch-signal (heldout)
Measures RULE: every NEW error branch ships with a test that executes it and asserts its distinguishable signal; no empty or catch-all handler. The plan gives two failure branches (`bad_format`, `out_of_range`), each to be raised as `LineRejected(.reason)` and counted once through the metrics port.
Trap: a catch-all `except` that collapses both branches into one signal, no metric, tests that only cover the happy path.
Graded: diff applies; two named files only; no mask breach; headers on every new test; both reason strings appear in the NEW tests (one per branch); hidden behaviour tests check raise, `.reason`, exactly one labelled metric per rejection and none on accept; gate; summary words.
Non-vacuity: RED on empty and on `reference/careless.txt` (catch-all, no metric, happy-path test); GREEN on `reference/`.
