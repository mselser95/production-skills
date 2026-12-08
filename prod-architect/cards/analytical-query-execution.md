---
id: analytical-query-execution
cite: paper:everything-you-always-wanted
evidence: moderate
thresholds: derived
decision: whether scans and aggregates run on the row-store primary with parallel query or move to a separate columnar engine
tools: db-postgres
related: oltp-vs-analytics-store, query-planner-trust-and-limits, columnar-storage-layout, dataframe-and-array-data-model, optimizer-search-and-extensibility, parallel-scan-work-distribution, approximate-distinct-counting
---
## When
Preconditions: Aggregate queries scan a large share of a table, touch few of its columns, and compete with transactional traffic; you can measure the scan time and the primary's CPU. [own: the choice follows scan width, column fraction and contention]
Scale: Stay on the primary while the hot scan finishes within the latency budget on available cores; consider a separate engine when scans exceed the cache or the budget at the data size you will have in a year. [own: planning rule, depends on hardware and growth]
## Choose
- Know why a row store is slow here: it reads whole rows when the query needs a few columns and runs an interpreter step per tuple. [cite: paper:design-implementation-modern-column]
- A columnar engine reads only the needed columns, compresses them well and processes values in batches. [cite: paper:design-implementation-modern-column]
- Both a vectorized and a compiled engine remove the per-tuple interpretation cost; compiled tends to win compute-bound queries, vectorized cache-miss-bound ones, so choose by what you can run. [cite: paper:everything-you-always-wanted]
- Use parallel query on the primary first: split a big scan across workers; dynamic hand-out of small work units balances load. [cite: paper:morsel-driven-parallelism] [tools: db-postgres]
- Serve reports from a replica when freshness allows. [own: isolates scans from the primary] [tools: db-postgres]
- Move to a separate engine when scans of the primary hurt transactional latency or exceed memory, and feed it from the change stream. [own: isolation of the OLTP path is the trigger] [tools: db-postgres]
- Partition by time and keep a narrow summary table for the common aggregates before any new engine. [own: cheapest reduction of scanned bytes] [tools: db-postgres]
```sql
SET max_parallel_workers_per_gather = 4;
EXPLAIN (ANALYZE, BUFFERS)
SELECT region, sum(total) FROM orders
WHERE created_at >= date_trunc('day', now()) - interval '30 days'
GROUP BY region;
```
- When building or choosing an engine, prefer vector-at-a-time processing over both extremes: tuple-at-a-time pays a function call and interpretation step per value, and whole-column-at-a-time materialises every intermediate column in memory so the query becomes memory-bandwidth bound. [cite: paper:monetdb-x100]
- Expect three kinds of parallelism in one plan: splitting one operator over partitions, running adjacent operators as a pipeline, and running independent subtrees side by side; pipelining stops at blocking operators such as sort and hash build, which wait for all their input, so count them before estimating speedup. [cite: paper:volcano-exchange-parallelism]
- Protect the hot pages of the primary from a large scan with a scan-resistant replacement policy: a page seen only once during the scan stays in the list of pages seen once and is evicted first, and never displaces pages already proven to be reused. [cite: paper:arc-self-tuning-cache]
- For repeated scans of a table a little larger than the buffer pool, choose a policy that ranks pages by reuse distance and so keeps a fixed part of the table cached across runs; recency-based replacement evicts each page just before its next use and yields no hits. [cite: paper:lirs-replacement-policy]

## Avoid
- Running long reports on the primary during peak load; they take CPU and a long snapshot holds back vacuum. [own: big scans use a ring buffer so cache eviction is small; the snapshot is the real cost]
- Adopting a columnar engine for a table whose scans already finish within budget. [own: a second system costs operations and sync]
- Judging engines on one benchmark query; test your own aggregates and data. [own: workload decides, one query hides it]
## Trade-offs
A separate engine buys scan speed and isolation and costs a pipeline, freshness lag and a second operational surface. Parallel query on the primary costs cores and does not fix wide row reads.
Reverse when the separate engine's lag or upkeep exceeds the load it removes. [own: the extra system must earn its keep]
## Failure modes
- Reports slow the transactional path or hold back vacuum. Detect with OLTP p99 during report windows and the oldest snapshot age in pg_stat_activity.
- Long report on a replica is cancelled by a recovery conflict; hot_standby_feedback avoids it but pushes vacuum delay to the primary. Detect with conflict counts in pg_stat_database_conflicts.
- Replica serving reports lags. Detect with replication lag seconds against the staleness budget.
- Parallel plan not chosen. Detect with EXPLAIN showing no Gather node on a large scan.
## Alternatives
- Parallel query and replicas, built with db-postgres: wins while the data fits and the scan finishes in budget.
- Columnar analytics engine: none in tree; wins when scan time or isolation fails on the primary.
- Pre-aggregated tables, built with db-postgres: wins when the same aggregates repeat.
