# Card-threshold measurements

Harnesses that replace an `[own:]` figure in a `prod-architect` card with a measurement this repo ran. A card cites one as
`[cite: bench:<id>]`; the id is a row of `prod-architect/cards/index.tsv` (SCHEMA.md "Measured sources"). The protocols for the
14 triggers still to measure are in `notes/fronts/system-design-card-sources.md`.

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

## breaker_window_bench.py (`bench:breaker-window-outage-detection`)

`python3 -I -B benchmarks/card-thresholds/breaker_window_bench.py [--seed N] [--out FILE]` (about 4 s CPU, stdlib only, no
container, no network). Poisson call arrivals at 0.5 to 50 calls per second, constant error probability, a sliding 10 s window
re-evaluated at every call; the breaker opens at more than 50 percent failures with at least N calls (N = 3, 5, 10, 20).
Two runs: 24 simulated hours at 1, 5 and 20 percent baseline errors (opens per day), and 1000 total outages per rate (share that
open within 30 s).

Statistic `card_rule_min_rate_for_95pct_open_in_30s`: 2 calls per second, the smallest grid rate where the card's rule (N = 20)
opens in at least 95 percent of total outages (99.1 percent at 2, 5.6 percent at 1, 0 at 0.5; N = 10 reaches 97.3 percent at 1).
No false opens at 1 or 5 percent baseline; 9 a day at a 20 percent baseline and 2 calls per second. Seed 20261212. Tolerance:
three reruns on the same Python gave byte-identical results files; the outage shares carry about 1.5 points of sampling error at
1000 trials and the false-open counts are one simulated day each (a count of 9 is one draw, not a rate).

Does not transfer: errors are independent and constant (real failures are bursty and correlated, which makes both false opens
and misses more likely); arrivals are Poisson at a fixed rate (real traffic has diurnal swings, so a breaker blind at night);
the window is cleared on open and half-open probing is not modelled; a grid statistic, so the true threshold lies between grid
rates (1 and 2). Keep replaying the dependency's own error trace before acting on the card's figure.

## hedge_load_bench.py (`bench:hedge-load-extra-load`)

`python3 -I -B benchmarks/card-thresholds/hedge_load_bench.py [--seed N] [--out FILE]` (about 20 s CPU, stdlib only, no
container, no network). One FIFO pool of 10 servers, Poisson arrivals at 30 to 90 percent utilisation, service time a lognormal
body (median 10 ms) with 2 percent of attempts 20 times slower. A hedge is a second attempt sent when the first has not finished
after a delay: the p95 of the service time on a quiet system (`idle`) or the p95 of the unhedged latency at that same load
(`loaded`); the losing copy is left to finish (`none`) or dropped when still queued (`queue`). 60 000 requests per run; a
second grid replays the no-cancel idle-delay case on 8 replicate seeds at 30 to 60 percent.

Statistic `no_cancel_max_rho_with_no_replicate_over_10pct_extra_load`: 0.45, the highest grid utilisation at which none of 8
replicates sent more than 10 percent extra server time (0 of 8 at 0.3, 0.4 and 0.45; 6 of 8 at 0.5; 8 of 8 at 0.6). Beside it:
a p95 hedge costs 4.4 to 4.7 percent extra busy time and cuts p99 by 81 percent at 0.3; with queued losers dropped and the delay
re-measured at the load, the p99 cut is 73 percent at 0.7, 33 percent at 0.8 and p99 is 53 percent worse at 0.9. The card's
"about 5 percent extra load" holds only while the hedge is not itself queued behind load. Seed 20261212. Tolerance: three reruns
on the same Python gave byte-identical results files; across Python versions or platforms allow 0.01 in the shares (the
simulation uses `random.Random(seed)` Gaussian and exponential draws and IEEE sums). The 0.45 sits at a tipping edge: the same
grid on the main seed alone puts the tip anywhere between 0.5 and 0.6, hence the 8 replicates; read it as "safe to about 0.4,
unsafe by 0.5", not as 0.45 exactly.

Does not transfer: attempts are independent (a slow node or a shared lock slows both copies, which erodes the hedge's gain and
adds its load); the pool is one shared queue (real balancers pick a replica, often the least loaded, which softens the tip); a
running loser is never cancelled in `queue` mode (full cancellation lowers the extra load further); the runaway cells are
finite-run artefacts (latency grows with the run length, so their absolute p99 is not a measurement, only "unstable" is); no
timeouts, retries, admission control or fan-out. Keep replaying the service's own latency trace before acting on the figure.

## retry_storm_bench.py (`bench:retry-storm-recovery`)

`python3 -I -B benchmarks/card-thresholds/retry_storm_bench.py [--seed N] [--out FILE]` (about 25 s CPU, stdlib only, no
container, no network). One FIFO pool of 10 servers, Poisson first requests at 60 or 80 percent utilisation, exponential service
(mean 10 ms); for 10 s the pool's capacity falls to 90, 70 or 50 percent, then returns. The client abandons an attempt after
200 ms and tries up to 3 attempts, with no wait, 100/200 ms waits, or full jitter, each with or without a retry budget (0.1 token
per first request, one per retry, at most 10 tokens); the callee either finishes an abandoned attempt (`serve`) or drops it while
still queued (`shed`). Three replicate seeds per cell; the 3 cells where the outage load exceeds the capacity are the "overload
cells".

Statistic `overload_cells_recovered_in_25s_serve_jitter_budget_of_3`: 2. The card's "a budget keeps the dependency at 1.1x" holds
(at most 1.099x across every cell, against 2.6x to 2.9x for 3 attempts without a budget; waits and jitter changed it by under
0.01x), but the budget is not recovery: with the load above capacity, 3 attempts without a budget never got back to 95 percent
answered in 25 s after the outage ended (0 of 3 cells on the jitter schedule, with or without shedding; a client that never retries recovered 3 of 3), the budget
alone recovered 2 of 3 (the 80 percent / 50 percent cell stayed saturated by abandoned work), and budget plus shedding recovered 3
of 3. Seed 20261212. Tolerance: three reruns on the same Python gave byte-identical results files; seeds 1 and 7 gave the same
six recovery counts and a budgeted amplification of 1.099; across Python versions or platforms allow 0.01x in the ratios (the
simulation uses `random.Random(seed)` exponential and uniform draws and IEEE sums). Recovery counts are of 3 cells and 3 replicates,
read them as a shape, not a rate.

Does not transfer: one client population with one shared budget (real budgets are per process, so the fleet-wide ratio depends
on how failures spread); arrivals are independent Poisson, so the benefit of jitter against synchronised clients (the card's
periodic spikes) is not measured, only that it left the amplification unchanged; a fixed 200 ms timeout and a fixed outage
shape (a capacity loss, not errors or lost connections); one pool, not a chain of retrying layers (the 27-call product is
arithmetic, not measured here); no admission control, circuit breaker or queue limit, which the card pairs with the budget. Keep
replaying a failure-injection run on the real call chain before acting on the card's figure.
