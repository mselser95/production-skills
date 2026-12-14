# System-design cards: sourcing the reversal triggers (p36)

dd1d4ab6 made every `prod-architect` card carry a `Reversal trigger:` with a number and a `[cite:]` or `[own: reason]`.
215 of 216 were written as `[own:]`. This pass takes the 25 most-routed cards and sources what a source states.

## Ranking
The skill finds cards by grepping header keys (SKILL.md step 2), so the templates and eval tasks name almost no card id
(18 mentions of one id, 0 for most). The rank is therefore a proxy: in-degree of the `related:` graph, plus 3 for a card
id named in SKILL.md or `references/`. Top 25 below, in rank order.

## Source library
`index.tsv` holds only DDIA chapters and papers, and `CITE_RE` accepts nothing else. Vendor documentation (Postgres, Kafka,
Redis limits) cannot be cited without a new index row, and a new row must be covered by 2 cards' decision bullets or take a
ledger row (a `max-rows` raise). A Reversal-trigger line never counts toward coverage. So no vendor source was added:
every `[cite:]` below is a paper already in the index. Numbers were read from the PDFs of those papers.

## The 25 cards (own -> cite where a source states the number)
| # | card | before | after |
|---|------|--------|-------|
| 1 | idempotency-and-retries | own | own, reason now says assumption + how to calibrate (retry-gap p99.9 x 2) |
| 2 | hot-key-and-skew-mitigation | own | own, 70% = 1.4x burst headroom; calibrate by knee load test |
| 3 | backpressure-and-overload | own (2x service time) | CITE wechat §4.1 (20 ms queue wait, 500 ms timeout) + own for the 1 min window |
| 4 | partitioning-and-rebalancing | own (2x mean) | CITE dynamo §6.2 (15% deviation from mean = out of balance); 30% scan share stays own |
| 5 | cache-aside-and-invalidation | own | own, break-even stated as arithmetic |
| 6 | durability-and-recovery | own | own, names the sign-off and the measurement |
| 7 | derived-data-and-reprocessing | own | own, 0.1% = 1 in 1000 sample floor |
| 8 | change-data-capture | own | own, fit to bytes retained in longest stall |
| 9 | tail-latency-and-fanout | own | CITE tail-scale (hedge after p95, ~5% extra load); fan-out 100 stays own |
| 10 | oltp-vs-analytics-store | own | own, 1 TB / 5 GB/s = 200 s |
| 11 | consensus-when-you-need-it | own | own, row-lease renewal assumption |
| 12 | multi-region-write-topology | own | own, 0.2 x 150 = 30 ms |
| 13 | index-and-access-path-choice | own | own, write amplification mechanism |
| 14 | deployment-substrate-choice | own | own, 10 services x 3 artefacts = 30 |
| 15 | batch-pipeline-design | own | own, 1/5 min startup = 80% useful |
| 16 | observability-from-day-one | own (1%) | CITE dapper §4.3 (1/1024 adequate; 1/16 = 2.12% latency, 1/1 = 16.3%); 1%/5% parts stay own |
| 17 | log-vs-queue-messaging | own | own, copy-per-reader mechanism |
| 18 | leader-follower-read-consistency | own | own, calibrate by own-write misses |
| 19 | leader-failover-and-sync-replication | own | own, 1/5 ms = 20% |
| 20 | isolation-level-choice | own | own, abort = one retry = +5% load |
| 21 | cross-service-transactions | own | own, 1 in 5 undo path |
| 22 | cache-sizing-and-admission | own | own, 5% memory = ~5% more items |
| 23 | cache-consistency-at-scale | own | own, reload-time assumption |
| 24 | rate-limiting-and-admission-control | own (2x service time) | CITE wechat §4.1 for the shed rule; per-instance overshoot stays own |
| 25 | stream-processing-semantics | own | own, 1/5 min startup = 20% |

Result: 5 of 25 triggers now carry a `[cite:]` (cards 3, 4, 9, 16, 24); 4 papers: WeChat overload control, Dynamo,
The Tail at Scale, Dapper. The other 20 stay `[own:]` because no source in the library states the figure; each reason
now names the arithmetic or assumption and the measurement that would calibrate it. For 3, 4, 16 and 24 the sourced number
replaced the card's own figure (2x service time, 2x mean, 1%), so the card's guidance shifted to the paper's figure.

## Spot-check of 5 citations (numbers read in the paper text)
| card | cite | number | where it appears |
|------|------|--------|------------------|
| tail-latency-and-fanout | paper:tail-scale §Hedged requests | hedge after 95th-percentile latency, ~5% extra load | CACM 56(2) 2013, "Hedged requests" paragraph under "Within Request Short-Term Adaptations" (also: 10 ms hedge, 99.9th 1,800 ms -> 74 ms for 2% more requests) |
| backpressure-and-overload | paper:overload-control-wechat-microservices §4.1 | overload threshold 20 ms average queuing time, task timeout 500 ms | SoCC'18, §4.1 "Overload Detection", closing paragraph |
| rate-limiting-and-admission-control | same | same | same |
| partitioning-and-rebalancing | paper:dynamo §6.2 | node is out of balance when its request load deviates over 15% from the average | SOSP'07, §6.2 "Load Distribution", paragraph "Balancing Performance and Durability" (imbalance ratio 20% at low load, ~10% at high) |
| observability-from-day-one | paper:dapper-large-scale-distributed §4.3 | latency cost 16.3% at 1/1, 2.12% at 1/16, -0.20% at 1/1024; 1/1024 adequate for high-volume services | Dapper tech report, §4.3 "Effect on production workloads", Table 2 and the text beside it |

Not proven: Dynamo's 15% is a node-load measure, used here for a partition-load trigger (the card now says "node's request
load"); WeChat's 20 ms is a production setting, not a derived optimum. Section names for Tail at Scale are the article's
unnumbered headings.

## Vendor documentation as a source kind (p45)

The "Source library" gap above is closed: `doc:<id>` is a third cite kind (SCHEMA.md "Vendor documentation"). A row of
`index.tsv` carries id, title, vendor, version, https URL, date accessed, the exact section, `authoritative_for` (card ids)
and the figure. `card-lint` checks the row's shape and the wiring: every cite resolves to a row, the row's cards cite it, and
no card outside the row cites it. Coverage rule, decided: a doc is covered by ONE live card named authoritative (books and
papers keep the 2-card rule, since their value is breadth; a doc is read for one number); never THIN; a superseded card does
not count; a Reversal-trigger cite counts for a doc (it does not for books and papers).

Counts of the top-25 reversal triggers carrying a `[cite:]`: before 5 of 25 (all papers), after 9 of 25 (5 papers, 5 docs; the
durability card takes 2 docs). The `[own:]`-only triggers fall from 20 to 16. The 16 left stay `[own:]` with their calibration
notes because no official page states their figure: I read the PostgreSQL, S3, DynamoDB, Redis, Aurora and Stripe
pages and found no vendor number for CDC slot lag (1 GB), analytics cut-off (1 TB / 10 M rows), lock-wait p99 (100 ms), index
drop share (1%), isolation abort share (5%), saga share (20%), substrate (10 services), batch interval, log-vs-queue, cache
admission filter, cache-consistency token (200 ms), cross-region mix, failover sync share, derived-data drift.
Newly sourced: idempotency-and-retries (24 h), hot-key-and-skew-mitigation (1,000 write units per partition; the 70% stays own),
durability-and-recovery (1 s; 3 x wal_writer_delay), leader-follower-read-consistency (100 ms; "usually much less than 100 ms" is a
typical value, not a limit, so it supports the return-to-replicas figure only loosely).

| card | cite | number | URL, section (page read 2026-12-12) |
|------|------|--------|-----------------------------------|
| idempotency-and-retries | doc:stripe-api-idempotent-requests | API v1 keys removed after at least 24 hours | https://docs.stripe.com/api/idempotent_requests, "Idempotent requests" |
| durability-and-recovery | doc:redis-persistence-appendfsync | appendfsync everysec: you may lose 1 second of data | https://redis.io/docs/latest/operate/oss_and_stack/management/persistence/, "Append-only file" > "How durable is the append only file?" |
| durability-and-recovery | doc:postgres-async-commit | risk window is at most three times wal_writer_delay | https://www.postgresql.org/docs/current/wal-async-commit.html, "Asynchronous Commit" |
| hot-key-and-skew-mitigation | doc:dynamodb-partition-throughput | every partition: max 3,000 read units and 1,000 write units per second | https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/bp-partition-key-design.html, page intro (adaptive capacity note) |
| leader-follower-read-consistency | doc:aurora-replication-replica-lag | replica lag usually much less than 100 milliseconds | https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/Aurora.Replication.html, "Aurora Replicas" |

Not proven: the pages were fetched once with curl and the sentences located in the extracted text; vendors edit docs, so the
`accessed` date is the only version pin (Redis and PostgreSQL use `latest`/`current` URLs). The Stripe 24 h is a retention age
the vendor applies, used as a retry-horizon default; the DynamoDB figure is a per-partition design capacity for that product, and
the card's generic "partition capacity" now cites it as the example. Check the section and number again before a card leans on them.

## Second pass over the 16 (p51, 2026-12-12)

Result: 0 of the 16 newly sourced; the top-25 count stays 9 of 25 carrying a `[cite:]`, 16 `[own:]`. No `doc:` row and no card
text changed. Pages read in full this pass (curl, text extracted, searched for the figure or a number the trigger derives from):

| page | section read | what it states | why it does not source a trigger |
|------|--------------|----------------|----------------------------------|
| https://etcd.io/docs/v3.5/tuning/ | "Time parameters" | heartbeat about max(avg RTT) x 0.5-1.5; election timeout default 1000 ms | tunes etcd's own leader timeouts; says nothing about a 100 ms lock wait on a row lease (consensus-when-you-need-it) or a 150 ms region round trip |
| https://kubernetes.io/docs/setup/best-practices/cluster-large/ | page body | cluster limits (nodes, pods per node) | a product ceiling, not a "10 services" move-to-orchestrator point (deployment-substrate-choice) |
| https://debezium.io/documentation/reference/stable/connectors/postgresql.html | WAL disk-space notes | warns an unread slot retains WAL without bound; no byte figure | no 1 GB or any size threshold (change-data-capture) |
| https://www.postgresql.org/docs/current/transaction-iso.html | "Serializable Isolation Level" | applications must retry serialization failures; no abort share | no 5% (isolation-level-choice) |
| https://www.postgresql.org/docs/current/warm-standby.html | "Synchronous Replication" | sync commit waits for the standby; no latency share | no 20% (leader-failover-and-sync-replication) |

Left `[own:]` with their calibration notes: change-data-capture, oltp-vs-analytics-store, consensus-when-you-need-it,
multi-region-write-topology, index-and-access-path-choice, deployment-substrate-choice, batch-pipeline-design,
log-vs-queue-messaging, isolation-level-choice, cross-service-transactions, cache-sizing-and-admission,
cache-consistency-at-scale, stream-processing-semantics, leader-failover-and-sync-replication, cache-aside-and-invalidation,
derived-data-and-reprocessing. Most are the card author's own break-even arithmetic, which no vendor publishes; citing a page
for them would cite a page that lacks the figure.

Not proven: absence is from reading the five pages above plus the p45 list, not an exhaustive search; the "beyond the top 25"
extension was not done.

## Measurement protocols for the 16 `[own:]` triggers (p66, 2026-12-12)

No page states these figures, so the repo measures them. Each row says what a run produces: the statistic that replaces the
card's number. "Laptop" = one container or local process, no network; "staging" = needs a real multi-node or multi-region setup,
which this repo does not own, so the row stays a protocol until someone runs it there. Cost = engineer time to build the harness
plus one run.

| # | card | measure | workload | environment | replacing statistic | cost |
|---|------|---------|----------|-------------|---------------------|------|
| 1 | change-data-capture | WAL bytes a stalled slot retains | PostgreSQL, logical slot, consumer paused, write load at 1x/2x/4x the service's peak TPS for the longest outage seen in a quarter | laptop for bytes per write (pgbench + `pg_replication_slots.restart_lsn` lag); disk limit is the target's | `retained_bytes = bytes_per_write x writes_per_s x outage_s`; the trigger becomes a fraction of free disk, not 1 GB | 0.5 day |
| 2 | oltp-vs-analytics-store | scan time per row and per GB of the OLTP store vs a columnar copy of the same table | one wide fact table (10 M and 100 M rows), 5 typical aggregates | laptop (PostgreSQL vs DuckDB/ClickHouse container) for the ratio; absolute rows/s per node is hardware's | `scan_gb_per_s` and the p95 time of the 5 queries against a stated interactive limit (say 5 s) | 1 day |
| 3 | consensus-when-you-need-it | acquire-latency p99 of a row lease under N contenders | `UPDATE ... WHERE expires < now()` lease, N = 2..64 workers, renew every 1/3 TTL | laptop PostgreSQL for the shape; the p99 level is the real network RTT's | `p99_acquire_ms` against N; the trigger becomes the N where p99 crosses the renew interval | 0.5 day |
| 4 | multi-region-write-topology | write latency vs share of non-home writes | home-region leader plus forwarders; inter-region RTT injected (tc netem 30/80/150 ms) | laptop with netem containers for the formula; real RTTs and consensus (Raft) round counts need two regions | `mean_write_ms = base + share x rtt` fitted; the share where it passes the SLO | 1 day (staging for real RTTs) |
| 5 | index-and-access-path-choice | write cost per extra index and read cost saved | pgbench write mix on a table with 0..6 indexes; reads by the indexed column at 0.1..10% of the mix | laptop PostgreSQL, fixed seed, shared_buffers set; IO on laptop SSD is not a cloud volume | `write_us_per_index` and `read_us_saved`; drop-share = write cost / (read saved x read share) | 0.5 day |
| 6 | deployment-substrate-choice | hand-kept artefacts per service and incidents from host drift | count deploy scripts, health checks, port maps per service in 3 real repos; drift incidents per quarter | this org's repos and incident log, not a machine | `artefacts_per_service` and `drift_incidents_per_service_quarter` | 1 day, data access |
| 7 | batch-pipeline-design | scheduler plus warm-up overhead of a run | trivially small batch (1 row) run 100 times on the chosen scheduler | the production scheduler (cron, Airflow, k8s CronJob); laptop is not its startup | `startup_s_p50` and p99; interval floor = startup / 0.2 | 2 hours |
| 8 | log-vs-queue-messaging | stored bytes and read cost per independent reader | same 1 M messages through a queue (per-reader copy) and a log (shared) with 1..8 readers | laptop Redis streams vs lists or Kafka/RabbitMQ container; bytes are transferable, throughput is not | `stored_bytes(readers)` slope and consumer lag | 1 day |
| 9 | isolation-level-choice | serialization-abort share and throughput cost | pgbench-style contended transfer workload at READ COMMITTED vs REPEATABLE READ vs SERIALIZABLE, with retry loop | laptop PostgreSQL for the shape; contention level is the workload's, so run at the service's measured hot-row share | `abort_share(contention)` and retry-load; the contention where abort share = 5% | 0.5 day |
| 10 | cross-service-transactions | share of operations that need a compensation | count sagas that ran a compensation step over a quarter of the service's own logs | production logs | `compensation_share` and `compensation_failure_per_1000` | 1 day, data access |
| 11 | cache-sizing-and-admission | hit-ratio points bought by 5% more items vs an admission filter | seeded Zipf trace, LRU vs LRU+5% items vs frequency-sketch admission | laptop, deterministic simulation. MEASURED below (`bench:cache-admission-hit-ratio`) | `plus5pct_items_gain_points` | done, 0.5 day |
| 12 | cache-consistency-at-scale | share of reads that miss their own write vs replica lag | write then read through replica; lag injected 50..1000 ms | laptop PostgreSQL streaming replica with a delayed apply; real lag distribution is the fleet's | `own_write_miss_share(lag_p99)` | 1 day |
| 13 | stream-processing-semantics | startup time of a batch job vs a long-running stream worker | 100 cold starts of the batch job, 100 restarts of the stream job | the production runtime; same as 7 | `startup_s_p50`; shortest interval where startup <= 20% | 2 hours |
| 14 | leader-failover-and-sync-replication | commit latency with and without a synchronous follower | pgbench write-only, `synchronous_commit` off/local/on with one standby; RTT injected 0.2..5 ms | laptop two-container PostgreSQL pair; real follower RTT and fsync cost are the deployment's | `commit_p50_ms` ratio sync/async at the real RTT | 0.5 day |
| 15 | cache-aside-and-invalidation | hop cost vs database read cost, and the hit ratio where they break even | time a cache GET and the DB read for the same 1 M keys, then replay a trace | laptop Redis plus PostgreSQL; the ratio of hop to read is what transfers only on the same network class | `breakeven_hit_ratio = hop / db_read` | 0.5 day |
| 16 | derived-data-and-reprocessing | drift detectable by an audit sample | plant drift d in 1 M rows, audit with samples of 100..10 000, 1000 trials | laptop, pure simulation (hypergeometric), plus the service's real audit job | `detect_prob(sample, drift)`; sample size for 95% detection at the tolerated drift | done, 2 hours. MEASURED below (`bench:audit-sample-detection`) |

What every row shares: a fixed seed, a results file of `statistic = value` lines, and a README stating the tolerance and what
does not transfer. A laptop run fixes the SHAPE (a slope, a ratio, a formula); the production LEVEL (disk size, RTT, fleet
contention) is the deployment's, so a trigger sourced from a laptop run states its formula and its scope, not a universal number.

## First measurement: cache-sizing-and-admission (p66)

Harness `benchmarks/card-thresholds/cache_admission_bench.py` (seeded Zipf trace, 1 M accesses, 100 k keys, 2 000-item cache;
LRU vs LRU with 5% more items vs LRU with a 4-bit count-min admission filter). Result file `results/cache-admission.txt`.
Statistic `max_plus5pct_items_gain_points = 0.479`: 5 percent more items buys at most about half a hit-ratio point on this
trace across Zipf exponents 0.8 / 1.0 / 1.2 (0.479, 0.478, 0.272). So the trigger's 1-point floor is about twice what the memory
alternative buys, and a filter holding 5% of memory only has to clear that. The filter itself gained 10.0 / 7.1 / 2.0 points
(an upper bound: a synthetic stationary Zipf is the best case for a frequency filter). The card now cites the measurement.
Does NOT transfer: the points are for this trace shape (stationary, independent references, unit-size items); a real trace with
scans, bursts or drift moves both numbers, so the card keeps "replay a production trace" as the production gate. A filter's real
memory share depends on item size: the sketch is 1.56% of cache memory at 1 KB items and 25% at 64 B items.
Rerun: `python3 -I -B benchmarks/card-thresholds/cache_admission_bench.py` (about 20 s CPU); rerun tolerance is exact (0.000)
on the same Python, 0.001 points across platforms.

Not proven: the other 14 are protocols only; the cost estimates are mine; no run on production traffic.

## Second measurement: derived-data-and-reprocessing (p74)

Harness `benchmarks/card-thresholds/audit_sample_bench.py` (1 M rows, drift 0.01 / 0.1 / 1 percent, samples 100 to 10 000, 1000
trials per cell, seed 20261212). Statistic `drift0p1_sample_for_95pct_detection = 2990`. A 1000-row sample misses 0.1 percent
drift 37.3 percent of the time (simulated; exact 36.8), so the card's assumed "cannot see" was an overstatement and its trigger
now cites the measurement. Does NOT transfer: uniform random sampling of independent drifted rows; clustered drift or a biased
audit key detects less. Rerun about 8 s CPU, byte-identical on the same Python.

## Third measurement: circuit-breaker-and-bulkhead-isolation (p83)

Not in the 16-row protocol table (that card's trigger is one of the other `[own:]` ones); chosen because a stdlib model answers it.
Harness `benchmarks/card-thresholds/breaker_window_bench.py` (Poisson arrivals, sliding 10 s window, open at more than 50 percent
failures of at least N calls, seed 20261212). Statistic `card_rule_min_rate_for_95pct_open_in_30s = 2`. The card's noise claim
held (no false opens at 1 or 5 percent baseline errors over 24 simulated hours) but the card was silent on the cost of the
20-call floor: below 2 calls per second the breaker is blind (a total outage opened it in 5.6 percent of runs at 1 call per
second, 0 at 0.5), and at a 20 percent baseline and 2 calls per second it opened falsely 9 times a day. So the measurement did
not contradict the trigger's rule; it added a scope the trigger lacked, and the card's trigger now states both. Does NOT transfer:
independent constant-rate errors and arrivals, no half-open probing. Rerun about 4 s CPU, byte-identical on the same Python.

## Fourth measurement: tail-latency-and-fanout hedging (p94)

Not in the 16-row protocol table either; a queueing model a stdlib simulation answers. Harness
`benchmarks/card-thresholds/hedge_load_bench.py` (10-server FIFO pool, 2 percent stragglers, hedge after the p95, seed 20261212).
Statistic `no_cancel_max_rho_with_no_replicate_over_10pct_extra_load = 0.45`. The card's "about 5 percent extra load" held at
30 to 40 percent utilisation (4 to 5 percent extra, p99 down 81 percent) and was contradicted above it: a hedge whose loser is left
to finish feeds itself (a queued request hedges, the hedge queues, wait grows, more requests hedge) and by 50 percent utilisation
6 of 8 replicates sent over 10 percent extra, 8 of 8 at 60. A delay taken from a quiet system's p95 hedged 13 percent at 70
percent utilisation; with queued losers dropped and the delay re-measured at the load the p99 cut was 73 percent at 70, 33 at 80
and negative at 90. The card's trigger now states the load ceiling and the cancel and re-measure rules. Does NOT transfer:
independent attempts, one shared queue, finite-run runaway magnitudes. Rerun about 20 s CPU, byte-identical on the same Python.

## Fifth measurement: retry-layering-and-schedule-across-call-chain (p104)

A queueing model a stdlib simulation answers, not in the 16-row table. Harness `benchmarks/card-thresholds/retry_storm_bench.py`
(10-server FIFO pool, 10 s capacity loss to 90, 70 or 50 percent, 3 attempts, 200 ms timeout, seed 20261212). Statistic
`overload_cells_recovered_in_25s_serve_jitter_budget_of_3 = 2`. The card's "a failing dependency sees 1.1x rather than 3x" held
(at most 1.099x against 2.6x to 2.9x), and backoff or jitter moved the ratio by under 0.01x, but the card's trigger judged the
budget by the load ratio and that was not enough: without a budget no overloaded cell recovered within 25 s of the outage ending
(0 of 3), the budget alone recovered 2 of 3, budget plus dropping abandoned queued work 3 of 3. The card's trigger now says to
pair the budget with dropping work nobody waits for and to judge by time to recover. Does NOT transfer: one shared budget, a
single pool rather than a chain, independent arrivals (jitter's de-synchronising benefit is unmeasured). Rerun about 25 s CPU,
byte-identical on the same Python.

## Sixth measurement: idempotency-and-retries (p112)

A retry simulation a stdlib harness answers, not in the 16-row table (the card's trigger said "keep twice the p99.9 retry gap").
Harness `benchmarks/card-thresholds/idempotency_window_bench.py` (ambiguous operations, full-jitter backoff cap 60 s, 7-day deadline,
outage tails exponential / lognormal / Pareto with a 20 s median, 1 M operations per shape, seed 20261212). Statistic
`max_dup_share_ppm_at_2x_p99_9_gap = 414`: twice the p99.9 gap leaves 6 duplicates per million for the light tail but 400 to 414 for
the heavy ones, 2.4 times fewer than at 1x; 5 to 10 times the gap was needed for 100 per million, and the 300 s broker window let 1085
to 4777 per million through. The card's trigger now says to read the window off the measured gap distribution at the tolerated
duplicate share, not off a multiple of one percentile. Does NOT transfer: the tail shape and the 5 percent outage share are
assumptions, the window starts at the first attempt, inspection bias of long outages is ignored. Rerun about 5 s CPU, byte-identical
on the same Python.


## Seventh measurement: partitioning-and-rebalancing consistent-hash tokens (p119)

A ring simulation a stdlib harness answers, not in the 16-row table (the card's trigger gave the 15 percent line but no token count).
Harness `benchmarks/card-thresholds/consistent_hash_bench.py` (10 and 100 equal nodes, 1 to 1024 random tokens per node, 400 or 60
rings per cell, seed 20261212). Statistic `min_vnodes_at_10_nodes_for_95pct_within_15pct = 512`: the mean worst node was 196 percent
over the mean at 1 token and 8 percent at 512, 95 percent of rings met Dynamo's 15 percent only from 512 tokens (512 to 1024 at 100
nodes), and a joining node moved the ideal 1/(N+1) of the keys on average at every token count. The card said "use consistent hashing"
and "rebalance at 15 percent" without saying the first does not give the second cheaply; its trigger now states the token count and
the fixed-partition alternative. Does NOT transfer: uniform keys and equal weights (load in requests deviates more), equal nodes, no
replication placement. Rerun about 11 s CPU, byte-identical on the same Python. Still unmeasured candidates: batch size vs
tail latency, queue backpressure thresholds, cache TTL vs staleness.

## Eighth measurement: queueing-utilisation-and-littles-law pool knee (p130)

A queueing model a stdlib simulation answers, not in the 16-row table. Harness `benchmarks/card-thresholds/pool_knee_bench.py` (M/M/c, one
FIFO queue, c = 1 / 10 / 50 / 100, utilisation 0.30 to 0.98, 600 000 arrivals per cell, seed 20261212). Statistic
`c10_max_rho_p99_wait_within_1S = 0.68`. The card's reversal trigger ("p99 wait above the service time at 60 percent") and
capacity-math's wait table (1, 2.3, 4, 9, 19 service times at 0.5 to 0.95) are one-lane numbers: p99 wait stayed within one service time
only to 0.28 at c = 1 but to 0.68 at 10, 0.92 at 50 and 0.94 at 100 (exact 0.30 / 0.70 / 0.92 / 0.96), and mean wait at 90 percent was 9.1,
0.69 and 0.07 service times at c = 1 / 10 / 50. The simulation agreed with Erlang C (means within 2 to 11 percent up to utilisation 0.94, knee within
one 0.02 step), so capacity-math's M/M/c formula stands and its one-lane table now says so with the c = 10 and 50 columns. The quoted (1 + Cs^2) / 2
multiplier held at one lane (2.5 to 2.7 for Cs^2 4) and overstated a 10-server pool (1.2 to 1.8). The card's trigger now splits the one-lane
and pool cases and points to Erlang C. Does NOT transfer: Poisson arrivals, exponential or one lognormal service, one shared queue, no
failures or abandonment; the knee is where waiting starts, not a safe ceiling (N-1 and service spread still apply). Rerun about 50 s CPU,
byte-identical on the same Python.

## Ninth measurement: consensus-timeouts-leases-and-coordination-service lease vs pause and clock step (p140)

A renewal simulation a stdlib harness answers, not in the 16-row table. Harness `benchmarks/card-thresholds/lease_skew_bench.py` (renew every
third of the term, lease T = k times the round-trip p99 with P = 1, 10, 150 ms, lognormal delay with 1e-3 loss, six holder pauses an hour,
seven forward clock steps a week, seed 20261212). Statistic `profileA_p99_10ms_min_k_pause_and_step_le_1_per_week = 100`. The card's trigger
("lengthen when timeouts sit under 5 times the p99" and "5 times leaves slack for a pause") was contradicted: at a 10 ms round trip 5 times
the p99 (50 ms) gave 184 false failovers a week against a pause with p99 200 ms, 1 a week needed 100 times (1 s), and at 150 ms 5 times still
gave 7. The network alone failed 2 and 3 times the p99 and two lost renewals in a row failed half the time. The card's trigger now takes the
floor from the holder's pause tail and the clock step and keeps 5 times the p99 only as a network lower bound, and notes a timestamp lease
loses the clock offset from its term. Does NOT transfer: pause profile, pause rate, step size and rate and loss are assumptions; independent
delays; no fencing. Rerun about 8 s CPU, byte-identical on the same Python. Still unmeasured: batch size vs tail latency, cache TTL vs staleness.

## Tenth measurement: backpressure-and-overload queue bound and queue age vs goodput (p145)

A queue simulation a stdlib harness answers, not in the 16-row table. Harness `benchmarks/card-thresholds/queue_bound_bench.py` (M/M/c, one
FIFO queue, a client timeout of 50 service times, 1.5 times capacity, c = 10, 150 000 arrivals per cell, seed 20261212). Statistic
`c10_D50_over1p5_max_f_cap_only_goodput_ge_95pct_of_best = 0.8`: with no deadline check a queue bound kept 95 percent of the best goodput only
while a full queue waited at most 0.8 of the timeout, collapsed to 37 percent of capacity at 1.0 and to zero from 1.5, and the card's
`queue_max: 200` (f = 0.4 at 10 workers and 10 ms, f = 4 at one worker) is not a constant: a bound sized for the healthy service time
collapsed when the service time tripled while an age drop held the ceiling. The card's trigger was extended, not reversed: size the bound as
0.8 x workers x timeout / service time and pair it with the age drop; its "average wait passes 20 ms against 500 ms" fires at 68 percent
utilisation for one worker and 96 for ten, and a per-request drop at that age drops 22 percent at one worker and 90 percent utilisation.
Sensitivity (halving or doubling the service-time spread, overload factor, timeout, worker count) moved the knee by at most one 0.1 step
(0.7 at one worker); the assumption that moves the item count is the service time itself, Q scaling as 1 / S. Does NOT transfer: Poisson
arrivals, exponential or gamma service, no retries, abandonment exactly at the timeout, expired work still served, stationary service
time. Rerun about 25 s CPU, byte-identical on the same Python. Still unmeasured: batch size vs tail latency, cache TTL vs staleness.

## Eleventh measurement: consumer-fetch-batching-and-inflight-cap batch size vs redelivery and tail latency (p163)

A simulation a stdlib harness answers, not in the 16-row table. Harness `benchmarks/card-thresholds/batch_size_bench.py` (one consumer,
lognormal handling time mean 0.1 s p99 0.5 s, 0.05 s fetch, 60 s ack deadline, a common downstream slowdown factor, seed 20261212).
Statistic `card_B60_max_slowdown_x_batch_time_over_deadline_le_1pct = 6`: the card's 60-message batch rode out a 6 times slowdown with
under 1 percent of batches redelivered (4.2 percent at 8); independent batch time p99 was 8.2 s against the rule's 30 s. The card's rule was
corrected, not reversed: batch size times the p99 is the same as batch times mean times 5 only when the p99 is 5 times the mean (mean 0.2 s
gave 4 times, 0.05 s gave 8); the card now sizes from mean times a named slowdown. Tail latency: at 0.9 of the B = 1 capacity the p99 was
minimised at B = 4 with a batch ack and 16 with a per-message ack (27 percent lower p99), and nothing was bought past that because the
consumer takes only what is queued. Sensitivity (mean, p99, deadline, fetch cost halved and doubled, utilisation 0.45 to 0.95) moved the
slowdown 3 to 12 and the best B 2 to 8. Does NOT transfer: independent lognormal times with one common slowdown, sequential handling, deadline
from the fetch and no prefetch queue, Poisson arrivals, no linger window. Rerun about 26 s CPU, byte-identical on the same Python. Still
unmeasured: cache TTL vs staleness.

## Twelfth measurement: ttl-budget-and-jitter cache TTL vs staleness and hit rate (p167)

Harness `benchmarks/card-thresholds/cache_ttl_bench.py` (2000 keys, Zipf exponent 1.0, 20 reads per second, one write per key per 300 s,
5 s lag, 1 s refill, seed 20261214). Statistic `expiry_only_hit_rate_at_card_ttl54_budget60_lag5_refill1 = 0.6503`. The card's TTL rule held
as a bound (oldest stale read 59.2 s at 54 s, 65.9 s at 60 s) but left the hit rate under the card's own 80 percent reversal line; 80
percent took 300 s with 33 percent stale reads. Delete on write with fills from the primary reached 80 percent at 900 s with 1.3 percent
stale; with fills from the lagging replica it was worse than expiry alone (44 percent), a second delete after lag plus refill gave 2
percent. The card now says to check the hit ratio the budget TTL leaves and to add a primary-read delete rather than lengthen it.
Sensitivity (Zipf 0.5 and 2, write rate, read rate, lag, delete loss halved and doubled): headline hit 0.41 to 0.95. Does NOT transfer:
clean Zipf, equal write rate per key, Poisson arrivals, no eviction or stampede, constant lag. Rerun about 13 s CPU, byte-identical on
the same Python.
