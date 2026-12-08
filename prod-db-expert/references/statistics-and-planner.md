<!-- sql-parse -->
# Statistics and the planner

Decision basis: the card `query-planner-trust-and-limits`. The planner chooses by estimated cost from table size and per-column
statistics. Wrong rows in, wrong plan out: fix the input before touching any cost setting.

## ANALYZE

- `ANALYZE schema.t;` samples the table and refreshes `pg_stats`; autovacuum runs it when changed rows exceed a threshold (`autovacuum_analyze_threshold + autovacuum_analyze_scale_factor * rows`; the default factor is 10 percent of the table).
- After a bulk load, a restore, a big delete, or a new column, run `ANALYZE` by hand (as `app_migrator` or the table owner: `app_ro` only gets a warning and skips); do not wait. After `pg_upgrade` to 18, most optimizer statistics are kept but extended statistics (`CREATE STATISTICS`) are not: recreate their data with `ANALYZE`. The upgrade docs suggest `vacuumdb --all --analyze-in-stages --missing-stats-only`, then `vacuumdb --all --analyze-only`. Statistics of the cumulative statistics system are not transferred either, so counters (`n_dead_tup`, scan counts) start fresh after an upgrade; the page does not mention `public.pg_stat_statements`: check it.
- Check freshness: `SELECT relname, last_analyze, last_autoanalyze, n_mod_since_analyze FROM pg_stat_user_tables WHERE relname = '<t>';`. A big table with the default scale factor can go a long time between analyzes: lower it per table (see `locks-vacuum-bloat.md`).
- Partitioned parents are not analyzed by autovacuum; run `ANALYZE parent;` yourself.

## Per-column statistics target

The default sample keeps 100 histogram buckets and up to 100 most common values. Skewed or high-cardinality columns that drive joins and
filters may need more:
```sql
ALTER TABLE t ALTER COLUMN c SET STATISTICS 1000;  -- rule of thumb range 200 to 1000
ANALYZE t;
```
Cost: longer analyze, slightly longer planning, larger `pg_statistic`. Rollback: `SET STATISTICS -1` (back to the default target), then analyze. Raise it only for a column
whose bad estimate you have seen in a plan: look at `n_distinct`, `most_common_vals` and `most_common_freqs` first.

## Correlated columns: extended statistics

The planner multiplies selectivities of separate predicates as if independent. For `WHERE city = 'X' AND zip = 'Y'` that underestimates rows
by orders of magnitude. Create multi-column statistics:
```sql
CREATE STATISTICS s_city_zip (dependencies, ndistinct, mcv) ON city, zip FROM addresses;
ANALYZE addresses;
```
`dependencies` fixes equality filters where one column determines the other; `ndistinct` fixes the group count in `GROUP BY a, b`; `mcv`
handles combinations of common values (also ranges and OR). Expressions are allowed in the column list. Rollback: `DROP STATISTICS s_city_zip;`.
Choose the kinds for the problem, not all three by default: observed on PostgreSQL 18.7, 2026-12-08, on 200000 rows where `zip` determines `city` (1000 zips, 100 cities), the estimate for one pair was about 2 rows with kinds `(dependencies, ndistinct, mcv)` or `(mcv)` alone (the default MCV list of 100 cannot hold 1000 pairs, and a pair outside it is estimated from the list's remainder), about 199 with `(dependencies)` alone (200 actual). Start with the kind that matches the symptom and re-check the estimate. Two limits, observed on the same data: `dependencies` help EQUALITY clauses only and can OVERestimate when the queried pair never occurs together (`city = 'city7' AND zip = 'z5'`, where `z5` belongs to another city: estimate about 199 rows, actual 0), and they do not cover ranges (`zip > 'z70' AND zip < 'z79'` with the city: estimate 200, actual 1600). The MCV list is bounded by the statistics object's own target: `ALTER STATISTICS s SET STATISTICS 2000; ANALYZE t;` made the list hold 1000 items and the same pair's estimate 200 (accurate), at the cost of a longer ANALYZE and a larger catalog entry. Inspect with `SELECT * FROM pg_stats_ext WHERE statistics_name = 's_city_zip';`. Prove it: the first misestimated node now lands within a few times of actual.

## Generic versus custom plans

A prepared statement (most drivers, by default after a few executions) may switch to a generic plan that ignores the parameter value.
For skewed columns the generic plan can be far worse than the custom one, or the reverse: it avoids planning cost. Symptom: fast with literals,
slow through the driver; `EXPLAIN (GENERIC_PLAN) <query with $1>` shows the generic form without running it (PostgreSQL 16 and later).
Control per session or role: `SET plan_cache_mode = force_custom_plan;` (or `force_generic_plan`, default `auto`). Prefer fixing the skew
(partial index, statistics) over forcing the mode globally. Connection poolers in transaction mode interact with prepared statements (owner: `connection-pooling.md`): the
module ships no pooler, so report a gap if pooling enters the picture.

## Planner settings: when and how

- No hints exist in core PostgreSQL. The levers are statistics, indexes, query shape and settings. An extension for hints is not in the module: do not propose one.
- `SET LOCAL` inside a transaction, or `ALTER ROLE ... SET`, scope a change to a query or a role; never edit the module's `postgresql.conf` to fix one query.
- Worth knowing: `random_page_cost` (default 4; on SSD storage a value near 1.1 to 2 is common, verify with plans before and after), `effective_cache_size` (how much cache the planner believes exists; informs index vs scan), `work_mem` (per sort or hash node, per connection: multiply before raising; check `Disk:` in plans and `log_temp_files`, which the module sets at 10 MB), `join_collapse_limit` and `from_collapse_limit` (many-table joins stop being reordered beyond them), `max_parallel_workers_per_gather`, `jit`.
- `enable_seqscan = off`, `enable_nestloop = off` and siblings are DIAGNOSTIC: use them in a throwaway session to learn what the planner would do and what it estimated, never as the fix. The plan's `Settings:` line shows any left in place.
- The module's `postgresql.conf` sets no memory or cost parameters, so the server runs on defaults (`shared_buffers` 128MB, `work_mem` 4MB unless the host or compose overrides them): capacity advice must start from reading `pg_settings`, and a finding that the defaults are too small for the data is a legitimate gap row.
