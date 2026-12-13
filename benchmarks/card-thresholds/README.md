# Card-threshold measurements

Harnesses that replace an `[own:]` figure in a `prod-architect` card with a measurement this repo ran. A card cites one as
`[cite: bench:<id>]`; the id is a row of `prod-architect/cards/index.tsv` (SCHEMA.md "Measured sources"). The protocols for the
16 triggers still to measure are in `notes/fronts/system-design-card-sources.md`.

Contract of a harness: stdlib or a named container only; a fixed `--seed`; writes `results/<name>.txt` with `statistic = value`
lines (the card-lint checks the index row's `statistic = figure` is still a line of that file); states its rerun tolerance and
what does not transfer to production.

## cache_admission_bench.py (`bench:cache-admission-hit-ratio`)

`python3 -I -B benchmarks/card-thresholds/cache_admission_bench.py [--seed N] [--out FILE]` (about 20 s CPU, stdlib only, no
container, no network). Replays a seeded Zipf trace through LRU, LRU with 5 percent more items, and LRU behind a TinyLFU-style
admission filter (4-bit count-min sketch, halved every 10 x cache-size observations), for Zipf exponents 0.8, 1.0, 1.2.

Statistic `max_plus5pct_items_gain_points`: the most hit-ratio points 5 percent more items bought across the exponents.
Seed 20261212 gives 0.479. Tolerance: three reruns on the same Python gave byte-identical results files; across Python versions
or platforms allow 0.001 points (the trace uses `random.Random(seed).random()` and IEEE sums, no `hash()`).

Does not transfer: the trace is stationary, independent and unit-size, so the filter's gain (10.0 / 7.1 / 2.0 points) is a best
case and real traces with scans or drift move every number; hit ratio only, no latency; the filter's memory share depends on item
size (1.56% at 1 KB items, 25% at 64 B). Keep replaying a production trace before acting on a card's figure.
