# Card-threshold measurements

Harnesses that replace an `[own:]` figure in a `prod-architect` card with a measurement this repo ran. A card cites one as
`[cite: bench:<id>]`; the id is a row of `prod-architect/cards/index.tsv` (SCHEMA.md "Measured sources"). The protocols for the
triggers still to measure are in `notes/fronts/system-design-card-sources.md`.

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

## idempotency_window_bench.py (`bench:idempotency-window-duplicate-share`)

`python3 -I -B benchmarks/card-thresholds/idempotency_window_bench.py [--seed N] [--out FILE]` (about 5 s CPU, stdlib only, no
container, no network). Only an ambiguous operation can duplicate: its first attempt committed the effect and the key but the
answer was lost, so the client retries; a retry arriving after the key's window (counted from the first attempt) applies the effect
again. The client retries with full-jitter backoff (base 1 s, cap 60 s, 7-day deadline) through 10 percent transient failures; for 5
percent of the operations the dependency is down for a residual time drawn from an exponential, a lognormal (sigma 2) or a Pareto
(alpha 1.2) tail, all with a 20 s median. 1 M ambiguous operations per shape, 3 replicate seeds; the window is a fixed value (300 s,
24 h) or a multiple (1 to 10 x) of the measured p99.9 gap.

Statistic `max_dup_share_ppm_at_2x_p99_9_gap`: 414 duplicates per million ambiguous operations, the worst shape (Pareto) at a window of
twice its p99.9 gap; the lognormal tail gives 400 and the exponential 6. The card's "keep twice that gap" therefore holds only for a
light tail: at 1x every shape lets about 1000 per million through (by definition of the percentile), and a heavy tail halves that
only 2.4 times at 2x; the smallest multiple under 100 per million was 2 (exponential), 5 to 10 (lognormal, borderline across seeds) and
10 (Pareto). A 300 s window (the shipped broker window) let 4 (exponential), 4777 (lognormal) and 1085 (Pareto) per million through;
24 h let 0 to 1. Seed 20261212. Tolerance: three reruns on the same Python gave byte-identical results files; seeds 1 and 7 gave 413 and
415 for the headline (allow 5 per million), p99.9 gaps within 4 percent, and the lognormal multiple for 100 per million moved between
5 and 10 (its 5x value, 93, sits next to the threshold). Across Python versions or platforms allow the same 5 per million (the run uses
`random.Random(seed)` uniform, exponential and lognormal draws and IEEE sums).

Does not transfer: the outage tail shape and the 5 percent share are assumptions, not measurements (a real gap distribution comes from
the service's own retry and redelivery trace, and that is what the card tells the reader to use); the residual downtime is the whole
outage duration, so the inspection bias of landing inside a long outage, which lengthens real gaps, is ignored; one client population
with one schedule and no jitter correlation; the window starts at the first attempt (a key refreshed on each replay needs a shorter
one, but not during an outage of the key store itself, where no replay reaches it); no key eviction, clock skew, or a broker
redelivery path with its own horizon; the ambiguous share is the caller's (here every operation counted is ambiguous, so the figures
are per ambiguous operation, not per request). Keep replaying the service's own gap trace before acting on the figure.


## consistent_hash_bench.py (`bench:consistent-hash-token-balance`)

`python3 -I -B benchmarks/card-thresholds/consistent_hash_bench.py [--seed N] [--out FILE]` (about 11 s CPU, stdlib only, no container,
no network). A ring of N equal nodes with V uniform random tokens each; a node holds the sum of the arcs its tokens own, which is its
exact share of uniformly hashed keys. Per cell the ring is redrawn 400 times (10 nodes) or 60 times (100 nodes); a ring's deviation is
its worst node's distance from the mean, and the card's 15 percent out-of-balance line (Dynamo, 6.2) is the pass mark. Adding a node
moves exactly the new node's arc total; the harness reports it over the ideal 1/(N+1). A fixed-partition row (P equal partitions dealt
round-robin) is arithmetic and printed for comparison.

Statistic `min_vnodes_at_10_nodes_for_95pct_within_15pct`: 512 tokens per node. At 10 nodes the mean worst-node deviation was 196
percent (1 token), 22 (64), 10.7 (256), 7.9 (512) and 5.5 (1024), and the share of rings within 15 percent was 0.000, 0.113, 0.905,
0.998 and 1.000. At 100 nodes it was 435, 35, 17, 12 and 8.6 percent and the first V with 95 percent of rings in range was 1024 (512
gave 0.933). The mean share moved by a joining node was 1.00 times the ideal at every V (0.96 to 1.08), but one ring in the batch
moved 5.0 times the ideal at 1 token and 1.1 times at 1024. Fixed partitions at a multiple of N were exactly even; 64 partitions on
10 nodes left the most-loaded node 9.4 percent over, on 100 nodes 56 percent. Seed 20261212. Tolerance: three reruns on the same Python
gave byte-identical results files; seeds 1 and 7 gave the same 512 for 10 nodes (256-token within-share 0.915 and 0.882, so the
256-versus-512 line sits near the 95 percent mark) and 1024 and 512 for 100 nodes (its 512 within-share was 0.933 and 0.950, on the
mark), so read the 100-node answer as 512 to 1024. Across Python versions or platforms the run uses `random.Random(seed).random()` and
IEEE sums: allow the 10-node figure to stay on 512 and the within-shares to move by 0.03.

Does not transfer: key hashes and tokens are uniform and every key weighs the same, so a hot key or skewed request mix (the card's
load deviation is in requests) deviates more, not less; equal nodes (a heterogeneous fleet gives tokens in proportion to capacity);
no replication, zone-aware placement or successor-list preference lists, which change which nodes share an arc; a ring that pins
tokens by an assignment algorithm (Cassandra's allocator, Dynamo's equal-size partitions) balances far better than random draws, which
is the card's reason to prefer fixed partitions. Keep reading the real ring's per-node request rate before acting on the figure.

## pool_knee_bench.py (`bench:pool-knee-wait-vs-utilisation`)

`python3 -I -B benchmarks/card-thresholds/pool_knee_bench.py [--seed N] [--out FILE]` (about 50 s CPU, stdlib only, no container, no
network). Open Poisson arrivals into c identical servers behind one FIFO queue, mean service time S = 1, exponential service, c = 1 / 10 /
50 / 100, utilisation 0.30 to 0.98 in steps of 0.02, 600 000 arrivals per cell (first 10 percent dropped). Per cell the simulated mean
wait, p99 wait and P(wait > 0) are written beside the exact Erlang C values. A second table reruns c = 1 and 10 with lognormal service
(Cs squared 4) on the same arrival stream and reports its mean wait over the exponential one, against the (1 + Cs squared) / 2 = 2.5 the
card quotes.

Statistic `c10_max_rho_p99_wait_within_1S`: 0.68. Highest grid utilisation at which the p99 wait stays within one service time was 0.28 at
c = 1, 0.68 at 10, 0.92 at 50 and 0.94 at 100 (exact 0.30 / 0.70 / 0.92 / 0.96). Mean wait at 90 percent utilisation was 9.1, 0.69, 0.07
and 0.02 service times at c = 1 / 10 / 50 / 100 (exact 9.0, 0.67, 0.073, 0.022), so capacity-math's "1, 2.3, 4, 9, 19" and the card's
"p99 wait above the service time at 60 percent" are one-lane numbers, and a 10-server pool at 60 percent has a p99 wait of zero.
Lognormal service with Cs squared 4 multiplied the mean wait by 2.5 to 2.7 at c = 1 (the card's 2.5) but only 1.2 to 1.8 at c = 10, so the
multiplier is a one-lane figure that overstates a pool. Seed 20261212. Tolerance: three reruns on the same Python gave byte-identical
results files; simulated means above 0.05 S ran within 2 percent (c = 1), 7 (10), 8 (50) and 11 (100) of exact up to rho 0.94, and up to 24 percent
away at rho 0.98 where the queue relaxes slowly, the p99 knee within one grid step (0.02) of the exact knee, and the c = 100 knee 0.94 sits one step under the exact 0.96.
Across Python versions or platforms the run uses `random.Random(seed)` and IEEE arithmetic: allow the knees to move by one grid step.

Does not transfer: Poisson arrivals and exponential (or one lognormal) service, so no bursts, retries, correlated load or a pool with
per-worker affinity; one shared queue (a queue per worker behaves as c = 1); no failures, timeouts, abandonment or warm-up; and the
unit is S, so a latency target needs the real service time. The knee says where waiting starts, not what is safe: a pool also needs its
N-1 case checked (a lost server of 10 lifts 0.68 to 0.76) and a margin for service-time spread. Keep reading the pool's own queue wait.

## lease_skew_bench.py (`bench:lease-false-failover-pause-tail`)

`python3 -I -B benchmarks/card-thresholds/lease_skew_bench.py [--seed N] [--out FILE]` (about 8 s CPU, stdlib only, no container, no
network). A holder renews a leader lease every third of its term T and the granter extends it to receipt plus T; a false failover is a gap
above T between two renewals the granter gets while the holder is alive. T is k times the round-trip p99 P (k = 2 to 1000, P = 1, 10, 150 ms).
Three disturbances: lognormal network delay (sigma 0.6) with 1e-3 loss over 2 000 000 renewals per k, holder pauses (six an hour, lognormal;
profile A p50 5 ms / p99 200 ms, profile B p50 1 ms / p99 20 ms; 400 000 sampled per cell) and granter forward clock steps (seven a week,
lognormal p50 5 ms, sigma 1.5). A second table shortens the term by a static offset, which is what a lease stored as a timestamp suffers.

Statistic `profileA_p99_10ms_min_k_pause_and_step_le_1_per_week`: 100. With a 10 ms round-trip p99 and profile A, a lease of 5 times the p99
(50 ms) saw 184 false failovers a week (93 pause, 0.6 clock step, 91 network loss), the pause and step rate fell to 1 a week only at 100 times
(1 s; 0.63), and 10 times sufficed only for profile B (0.5) or a 150 ms round trip (profile A 0.23 pause, 5 times gave 1.25). The network alone
failed a lease of 2 and 3 times the p99 at 1,010 and 110 per million renewals, and two lost renewals in a row failed about half the time
(5e-7 per renewal at 1e-3 loss, the single event in 2 000 000 at larger k, so read the network column above k = 5 as that floor, not a
measured tail). A 50 ms offset took the 5 times case from 93 to 1,010 pause failovers a week. Seed 20261212. Tolerance: three reruns on the
same Python gave byte-identical results files; the pause figures rest on 400 000 samples (about 6 percent standard error at 0.6 a week, the
statistic sits a grid step above the point where the rate crosses 1), and across Python versions or platforms allow the minimum k to move one
grid step.

Does not transfer: the pause profile, its six-an-hour rate, the clock-step size and rate and the 1e-3 loss are assumptions, not
measurements (the figure scales linearly with the pause and step rates, and the minimum k with the pause tail); delays are independent, so no
correlated congestion or partition; one holder, one granter, a challenger that takes the lease the instant it expires; no real GC, scheduler,
renewal retries within a cycle, or fencing (which makes the false failover harmless to correctness, not to availability). Keep replacing the
profile with the service's own measured pause and skew tail before acting on a card figure.

## queue_bound_bench.py (`bench:queue-bound-goodput-knee`)

`python3 -I -B benchmarks/card-thresholds/queue_bound_bench.py [--seed N] [--out FILE]` (about 25 s CPU, stdlib only, no container, no
network). c identical servers behind one FIFO queue, Poisson arrivals, exponential service of mean S, and a client that gives up D after
it arrived (D = 50 S, so a 10 ms service is a 500 ms timeout); a request served after D is wasted. Goodput share = requests served within D
per unit time over the capacity c / S. Policies on the same streams: `cap` (reject on arrival when Q wait, serve every accepted request,
expired or not), `age` (drop at the head of the queue a request that waited more than A), `cap+age` (A = D). Q is written as
f x c x D / S, so f is the full-queue wait as a share of D. 150 000 arrivals per cell, first 10 percent dropped.

Statistic `c10_D50_over1p5_max_f_cap_only_goodput_ge_95pct_of_best`: 0.8. At 1.5 times capacity, 10 servers, the cap-only goodput share was
0.998 up to f = 0.8, 0.94 at 0.9, 0.37 at 1.0 (63 percent of what was served was already expired) and 0 from 1.5 up, as was the unbounded
queue; rejecting a third of the offered load is the price at every f. `cap+age` with D held 0.70 at f = 1 and 0.17 at f = 5 (the queue
head is old, the work behind it expires while it waits), and `age` alone held 0.996 to 0.9999 for A = 0.04 D to 0.8 D with no cap at all.
A bound sized for the healthy service time (the card's queue_max 200 is f = 0.4 at 10 servers, 10 ms, 500 ms) then fails when the
service time rises: goodput share against the ceiling 1 / m was 0.998 / 1, 0.666 / 0.667, 0.489 / 0.5 and 0.001 / 0.333 at m = 1, 1.5, 2
and 3 times the service time, while the age rule kept 0.998, 0.666, 0.499 and 0.332. The same 200 items read on ONE worker is f = 4: goodput
0. Cost at normal load (D = 50 S): at 90 percent utilisation a cap of f = 0.1 rejects 10 percent at one worker and 0.05 percent at ten,
f = 0.5 rejects 0.7 percent at one worker and nothing at ten or fifty; dropping every request older than 0.04 D drops 22 percent at one
worker (0.16 at 70 percent utilisation) and 1.1 percent at ten, 0.4 D drops 1.3 percent at one worker and nothing at ten. The mean wait
reached 0.04 D (20 ms of 500) at 68 percent utilisation for one worker, 96 for ten and not by 98 for fifty (seed 20261212; seeds 1 and 7
gave 68 percent for one worker and 98 for ten).

Assumptions, each with the row that moves the headline (table 2, knee f for cap-only; headline 0.8): the service-time spread Cs squared
(assumed 1, exponential) at 0.5 and 2 gave 0.9 and 0.8 (0.25 gave 0.9, 4 gave 0.8); the overload factor (assumed 1.5) at 1.25 and 3 gave
0.8 and 0.9 (the 2.0 doubling of the 1.5 excess is inside the range); the timeout in service times (assumed 50) at 25 and 100 gave 0.8 and
0.9; the worker count (assumed 10) at 1 gave 0.7 and at 50 gave 0.9. So the figure does not move by more than one 0.1 grid step under any
halving or doubling, because Little's law fixes it: the wait of a full queue is Q S / c. The assumption that does move a count is the
SERVICE TIME S itself (assumed fixed): Q in items scales as 1 / S, so a service time that doubles takes f = 0.4 to 0.8 (the knee) and one
that triples takes it past 1 (table 4). The 95 percent line is between f = 0.8 and 0.9 (goodput share at f = 0.9 was 0.943, 0.967 and 0.958 on
seeds 20261212, 1 and 7, so the knee read 0.8, 0.9 and 0.9), so read the answer as 0.8 to 0.9 and act on 0.8. Tolerance: three reruns on the same Python gave
byte-identical results files; across Python versions or platforms allow the knee to move one grid step (0.1).

Does not transfer: Poisson arrivals and one gamma or exponential service family, so no bursts, retries, correlated load or heavy service
tail beyond Cs squared 4; one shared FIFO queue (a queue per worker behaves as c = 1, knee 0.7); the client abandons at exactly D with no
retry, and a server that serves expired requests (the case measured; a server that checks the deadline is the `cap+age` and `age` rows); a
stationary service time and no dependency stall; no priorities, LIFO or adaptive queue discipline, which change what an old request
costs. The unit is S, so a latency target needs the real service time and worker count. Keep reading the queue's own age and wait.

## batch_size_bench.py (`bench:batch-size-redelivery-slowdown`)

`python3 -I -B benchmarks/card-thresholds/batch_size_bench.py [--seed N] [--out FILE]` (about 26 s CPU, stdlib only, no container, no
network). One consumer, per-message handling time lognormal with mean 0.1 s and p99 0.5 s, a 0.05 s fetch, a 60 s ack deadline measured from
the fetch. Part A: 6000 batches per batch size B (1 to 400); a downstream slowdown s multiplies every handling time in a batch at once
(s = 1 is the independent case), and the share of batches past the deadline is read at s in 1, 2, 3, 4, 5, 6, 8, 10, 12, 15, 20. Part B:
Poisson arrivals at 0.9 of the B = 1 capacity, 100 000 messages, the consumer takes min(B, queued) per fetch, p99 of (ack time - arrival)
with the ack at the end of the batch or as each message ends.

Statistic `card_B60_max_slowdown_x_batch_time_over_deadline_le_1pct`: 6. The card's B = 60 (the batch x p99 rule, 30 s of a 60 s deadline)
held under 1 percent of batches past the deadline up to a 6 times slowdown (4.2 percent at 8); the independent batch time p99 was 8.2 s,
so the rule is 3.7 times conservative if handling times are independent and about right against a correlated slowdown, which is the
failure that redelivers (a stalled database slows every message). The tolerated slowdown for the other batch sizes was 20 at B = 1 and 10,
12 at 30, 4 at 100, 2 at 200, 1 at 400. Part B: the B minimising p99 latency was 4 with a batch ack (5.2 s at B = 1, 1.85 s at 4, 2.07 s
from 32 up, because the consumer only takes what is queued and never waits to fill a batch) and 16 with a per-message ack (p99 1.51 s, 27
percent under the batch ack at B >= 16); a bigger batch bought nothing past that at this load.

SENSITIVITY (each assumed parameter halved or doubled; max slowdown at B = 60 / B minimising batch-ack p99; headline 6 / 4): mean
handling time 0.05 s gave 8 / 8, 0.2 s gave 4 / 4; p99 0.25 s gave 8 / 4, 1.0 s gave 4 / 4; deadline 30 s gave 3 / 4, 120 s gave 12 / 4
(the slowdown scales with the deadline); fetch cost 0.025 s and 0.1 s gave 6 / 4 both; utilisation of the B = 1 capacity 0.45, 0.8, 0.95
gave B = 2, 4, 4. So the slowdown the card's batch survives moves by 0.5 to 2 times with the mean and the deadline (it is 0.4 to 0.8 of
deadline / (B x mean), the lognormal tail taking the rest), which is why the card now sizes from the MEAN times a named slowdown; the p99 enters only through the spread.
Tolerance: three reruns on the same Python gave byte-identical results files (seed 20261212); across Python versions or platforms
allow one grid step on the slowdown (the share at 8 is 4.2 percent, so 6 holds with a wide margin, and the 1 percent line sits between
6 and 8); 6000 batches put about 0.3 points of sampling error on a 1 percent share.

Does not transfer: handling times are lognormal and independent except for one common slowdown factor (real slowdowns are heavy
tailed, partial and per downstream call); a single consumer and sequential handling (a concurrent handler with N in flight shortens the
batch time by up to N); the ack deadline is measured from the fetch and nothing waits in a prefetch queue (the card's own Avoid bullet:
prefetch time counts against the deadline); no rebalance, no heartbeats, no extend-deadline call; arrivals Poisson, load constant; the
fetch never waits for a batch to fill (a linger window would add its length to every latency). Keep reading the real batch duration
histogram against the deadline.

## cache_ttl_bench.py (`bench:cache-ttl-staleness-hit-rate`)

`python3 -I -B benchmarks/card-thresholds/cache_ttl_bench.py [--seed N] [--out FILE]` (about 13 s CPU, stdlib only, no container, no
network). 2000 keys, reads Poisson per key with rates Zipf with exponent 1.0 over the rank (20 reads per second in all), writes Poisson at
1 per 300 s per key, 5 hours simulated and the last 4 measured. A miss starts one fill; the fill reads the origin as of 5 s before it
starts when it goes through a lagging replica, becomes usable 1 s later and lives one TTL from then. A read is stale when a write landed
after the entry's snapshot; its staleness age runs from the first such write. Four modes on TTL 1, 5, 15, 30, 54, 60, 300, 900, 3600 s:
expiry only; delete on write (0.5 s mean delay, 1 percent lost) with fills from the lagging replica; the same with fills from the
primary; the same with a second delete 6 s after the write.

Statistic `expiry_only_hit_rate_at_card_ttl54_budget60_lag5_refill1`: 0.6503. The card's TTL rule holds as a bound (the oldest stale read
was 59.2 s at 54 s and 65.9 s at 60 s, against the 60 s budget) but it leaves the hit rate at 65 percent, under the card's own 80 percent
reversal line; 80 percent took 300 s (hit 0.837) where 33 percent of reads were stale and the oldest was 304 s. Delete on write with
fills from the primary: stale 0.4 percent at 54 s, 80 percent hits at 900 s (hit 0.833, stale 1.3 percent, origin loads 3.3 per second
against 3.2 for expiry at 300 s, and 6.6 deletes per second); no TTL beyond 900 gave more than 0.838 because each write is a miss. Delete
on write with fills from the replica: stale 44 percent at 900 s, worse than expiry alone (33 percent at 300 s; at 54 s 8.7 against 7.4
percent), because a fill inside the lag window stores the old row for a full TTL; the second delete brought it to 2 percent. The p99 age
of a stale read stayed at or above 5 s at every TTL of 5 s and up in every mode with 1 percent of deletes lost (the lost ones age out by
TTL); only the primary fill at TTL 1 gave 1.7 s (5.6 s at TTL 5). Simulator check (no lag, no refill, TTL 60): hit 0.6726 against 0.6723 analytic, stale
0.0625 against 0.063.

SENSITIVITY (each assumed parameter halved or doubled; expiry-only hit at 54 s / stale at 54 s / smallest TTL on 54, 300, 900, 3600 with
80 percent hits: expiry, primary-fill delete; headline 0.65 / 0.074 / 300, 900): Zipf exponent 0.5 gave 0.41 / 0.050 / 900, none;
exponent 2.0 gave 0.95 / 0.110 / 54, 54 (the budget TTL is enough). Write rate 1 per 600 s gave 0.65 / 0.039 / 300, 300; 1 per 150 s gave
0.65 / 0.138 / 300, none (the delete cap fell under 80 percent). Read rate 10 per second gave 0.57 / 0.063 / 900, none; 40 per second gave
0.73 / 0.079 / 300, 300. Replica lag 2.5 s gave 0.65 / 0.066 / 300, 900; 10 s gave 0.65 / 0.088 / 300, 900 (the oldest stale read 64.7 s at
a 54 s TTL: the card's subtraction of the lag is what holds the bound). Lost deletes 0.5 and 2 percent changed stale under 1 point. In
every row the primary-fill delete left 20 to 25 times fewer stale reads than expiry at 54 s, and the replica-fill delete left more than
expiry in 8 of the 10 rows (not at Zipf 0.5 or lag 2.5 s). What moves the answer is the popularity skew and the read rate (together the per-key reuse interval), then the write
rate; the headline hit rate ranges 0.41 to 0.95.
Tolerance: three reruns on the same Python gave byte-identical results files (seed 20261214); across Python versions allow 0.01 on hit
rates and 0.01 on stale shares at TTLs up to 60 s (longer TTLs rest on about 12 writes per key per hour, so a stale share can move 0.03).
The 80 percent TTLs sit on a coarse grid; the truth lies between 60 and 300 s for expiry (hit 0.66 and 0.84).

Does not transfer: popularity is a clean Zipf and every key is written at the same rate (real writes concentrate on hot keys, which lowers
what a delete saves), reads and writes are Poisson (no bursts, no diurnal curve), the cache never evicts (a capacity limit lowers hit
rate and hits the tail keys first), no stampede on a hot expiry or negative caching, lag and refill are constants (real lag has a tail),
the fill of a delete race reads exactly one snapshot, a delete is lost with a fixed probability, and no jitter (the card's spread would
move the peak age to TTL x 1.2). Read the real age-at-read samples against the budget.
