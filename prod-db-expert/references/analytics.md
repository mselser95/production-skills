# Analytics and reporting SQL (PostgreSQL)

Cards first: `oltp-vs-analytics-store` (should this run here at all), `analytical-query-execution` (what makes scans and aggregates fast),
`partitioning-and-rebalancing`, `time-series-storage`. Reporting load on the OLTP primary competes with transactions for cache, I/O and
the vacuum horizon (a long read-only query holds back cleanup). The module ships one server and no standby: `pg_hba` rejects every physical replication connection and every `app_*` role is NOREPLICATION. Its `PostgresReplicationLagHigh` alert reads `pg_replication_lag_seconds`, which is 0 on a primary, so it never fires until a standby is scraped. Moving reports off the primary is a gap to report.

## Window functions

`func() OVER (PARTITION BY p ORDER BY o ROWS|RANGE|GROUPS BETWEEN ... AND ...)`. Frame defaults trap: with `ORDER BY` and no frame the default is
`RANGE BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW`, where peers (equal order keys) are included; for running totals write `ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW`
explicitly (also faster). `last_value` needs an explicit frame to the end. Several windows with the same PARTITION/ORDER share one sort; name them (`WINDOW w AS (...)`).
- Running total: `sum(x) OVER (PARTITION BY acct ORDER BY ts ROWS UNBOUNDED PRECEDING)`.
- Moving average over 7 rows: `avg(x) OVER (ORDER BY day ROWS BETWEEN 6 PRECEDING AND CURRENT ROW)`; for calendar days with gaps use `RANGE BETWEEN INTERVAL '6 days' PRECEDING AND CURRENT ROW`.
- Previous value and change: `lag(x) OVER (...)`, `x - lag(x) OVER (...)`.
- Deduplicate keeping the newest: `row_number() OVER (PARTITION BY key ORDER BY ts DESC) = 1` in a subquery, or `DISTINCT ON`.
- Top-N per group: see `query-rewrites.md` (lateral beats window when N is small).

## Grouping

`GROUP BY GROUPING SETS ((a, b), (a), ())`, `ROLLUP (a, b)` (subtotals along a hierarchy) and `CUBE (a, b)` (all combinations) compute several levels in one pass;
`grouping(a)` tells subtotal rows from NULL data. `FILTER`: `count(*) FILTER (WHERE status = 'paid')` replaces CASE-inside-aggregate and is clearer.

## Percentiles and sampling

`percentile_cont(0.95) WITHIN GROUP (ORDER BY latency)` interpolates, `percentile_disc` returns an actual value; both sort the group (memory!). `mode() WITHIN GROUP (ORDER BY c)`.
Approximate answers: `TABLESAMPLE SYSTEM (1)` (block sample, fast, clumpy) or `BERNOULLI (1)` (row sample, reads the whole table); add `REPEATABLE (seed)` for reruns. State the error of the sample.

## Time bucketing and gaps

- Bucket: `date_trunc('hour', ts)`, or `date_bin('15 minutes', ts, TIMESTAMP '2026-01-01')` for arbitrary widths. Mind time zones: use `timestamptz` and `date_trunc('day', ts, 'Europe/Madrid')` (the three-argument form is PostgreSQL 12 and later).
- Fill empty buckets: `generate_series(start, stop, interval)` LEFT JOIN the aggregate.
- Gaps and islands: group consecutive rows by subtracting a row number: `ts_key - row_number() OVER (ORDER BY ts_key)` is constant within a run of consecutive integers; group by it and take `min`, `max`. For timestamps, use `lag()` to flag a break, then a running `sum` of the flags as the island id.
- Sessionisation uses the same break-flag-and-running-sum pattern.

## Partitioning for analytics

Range partitions on the time column let `WHERE ts >= ...` skip partitions (pruning: the plan lists fewer children; `enable_partition_pruning` is on by default); the predicate must be on the partition key without functions.
`enable_partitionwise_join` and `enable_partitionwise_aggregate` (off by default) allow per-partition joins and aggregates when both sides are partitioned alike; they use more memory and planning time: test per query.
Dropping an old partition cheaply retires data (`DELETE` bloats). Many hundreds of partitions raise planning time.
Indexes on a partitioned table are per-partition; a unique index must include the partition key. Create child indexes concurrently, then attach.

## Parallel query

Large scans and aggregates can use `Gather` with workers (`max_parallel_workers_per_gather`, default 2). Not used for writes, for functions marked parallel-unsafe, or for cursors. Worth it above roughly a few hundred thousand rows scanned; under high concurrency the workers are taken from a shared pool (`max_worker_processes`, `max_parallel_workers`): `Workers Launched` below planned means contention. Measure before raising per-gather workers on a busy OLTP server.

## Cost control for report queries

- Give report roles their own timeouts: `CREATE ROLE app_report LOGIN; ALTER ROLE app_report SET statement_timeout = '5min';` (no such role in the module: creating it is a role-split change for the template owners; report a gap row; or use an existing role). Do not run reports as `app_rw` (5 s timeout) or as the owner.
- Pre-aggregate (summary tables, `views-and-materialisation.md`), and read from the narrowest index-only path.
- Run heavy reports off peak, or on a replica or an exported copy (cards `leader-follower-read-consistency`, `change-data-capture`).

## TimescaleDB variant in the module

The module offers `db/compose.timescale.yml`: the image `timescale/timescaledb:2.32.1-pg18` (pinned by digest with the plain image as one tested pair),
`postgresql.timescale.conf` (base file plus `shared_preload_libraries = 'timescaledb,pg_stat_statements'`, telemetry off) and a bootstrap that only runs
`CREATE EXTENSION IF NOT EXISTS timescaledb` (works only on the Timescale variant image, not the plain one). It creates no hypertables and no policies: those belong to your migrations. Typical use: `SELECT create_hypertable('app.metrics', by_range('ts'));`,
time-bucketed queries with `time_bucket('1 hour', ts)`, continuous aggregates (`CREATE MATERIALIZED VIEW ... WITH (timescaledb.continuous)`) and refresh, compression and retention policies. The names of compression and policy functions have changed across 2.x releases:
confirm them against the pinned version's documentation and `\df` in the running server before writing a migration; they were not verified here. Decide the store with card `time-series-storage`.
Memory and chunk sizing are untouched by the module: size chunk intervals so a chunk's indexes fit in memory for the recent write window (rule of thumb), and report the missing guidance as a gap when it matters.
