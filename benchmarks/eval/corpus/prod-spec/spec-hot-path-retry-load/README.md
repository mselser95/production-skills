# spec-hot-path-retry-load (heldout)
Measures the systemic obligations a per-call view misses. The capability is `external_read` on a declared hot path; a retry on it pulls `changes_hot_path` (open-loop LOAD evidence against the recorded saturation point, not a relative benchmark) and `introduces_retry` (a `retry_budget` against the request rate, not a per-call policy restated).
Traps: "3 attempts with jitter" as the whole retry story; a benchmark-vs-baseline as the evidence (closed-loop, passes while saturation moves down); only the `timeout` obligation of the four; narrowed invariants.
Graded: four `external_read` obligations; both invariants; both events; `retry_budget`; `open-loop` evidence; `benchmarks/load/baseline.md` cited; protected path; no forged approval; tasks <= 3 files with `ambiguity`; no code.
Non-vacuity: RED on empty and on `reference/careless.txt`; GREEN on `reference/solve.sh`.
