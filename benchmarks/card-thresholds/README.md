# Card-threshold measurements

Harnesses that replace an `[own:]` figure in a `prod-architect` card with a measurement this repo ran. A card cites one as
`[cite: bench:<id>]`; the id is a row of `prod-architect/cards/index.tsv` (SCHEMA.md "Measured sources"). The protocols for the
15 triggers still to measure are in `notes/fronts/system-design-card-sources.md`.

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

## audit_sample_bench.py (`bench:audit-sample-detection`)

`python3 -I -B benchmarks/card-thresholds/audit_sample_bench.py [--seed N] [--out FILE]` (about 8 s CPU, stdlib only, no
container, no network). Plants drift in 0.01, 0.1 and 1 percent of a 1 M-row derived copy, draws 1000 random samples of 100 to
10 000 rows per cell without replacement and counts the share holding at least one drifted row; it also states the exact
hypergeometric detection and the smallest sample reaching 95 percent.

Statistic `drift0p1_sample_for_95pct_detection`: 2990 rows for 0.1 percent drift (29 512 for 0.01, 299 for 1). The simulation
puts a 1000-row sample's miss share at 37.3 percent for 0.1 percent drift (exact 36.8), so the card's "1000 rows cannot see 1 in
1000" is wrong as worded: it sees it 62 percent of the time and misses it 37 percent. Seed 20261212. Tolerance: three reruns on
the same Python gave byte-identical results files; the figure in the index is the exact value (no sampling noise), the simulated
shares carry about 1.5 points of sampling error at 1000 trials (largest simulated-vs-exact gap 3.6 points at 10 000 rows, 0.01%).

Does not transfer: the sample is uniform random and the drifted rows are independent; drift clustered in a partition, an audit
that samples by recent key or by a hot range, or a check that compares only counts and sums, detects less. Row count is fixed at
1 M (detection depends on the drifted count, not the table size, once the table is large). The card's production gate stays the
service's own audit job.
