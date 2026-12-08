<!-- sql-parse -->
# The evidence loop (PostgreSQL 18)

Find the workload that matters, capture its plan without taxing production, change one thing, measure again. Every number below is a
rule of thumb with its reason; none is a fact about your system. Roles and what each may see: `SKILL.md` step 1 (the module's
`app_monitor` sees all sessions and statement text; plan as `app_ro` or `app_rw`).

## Playbook A: which statements deserve attention

Symptom: "the database is slow" with no named query, or a named query and no idea whether it is the real cost.
Evidence, as `app_monitor`, schema-qualified (`public.pg_stat_statements`):
```sql
-- top by total time: what the server spends its life on
SELECT queryid, calls, round(total_exec_time::numeric, 0) AS total_ms,
       round(mean_exec_time::numeric, 2) AS mean_ms, round(stddev_exec_time::numeric, 2) AS sd_ms,
       rows / NULLIF(calls, 0) AS rows_per_call,
       round((100 * total_exec_time / sum(total_exec_time) OVER ())::numeric, 1) AS pct_total,
       left(query, 80) AS q
FROM public.pg_stat_statements
ORDER BY total_exec_time DESC LIMIT 15;
```
Read it by sorting four ways, because each ordering finds a different disease:
- total time: where capacity goes; a 2 ms query called 50 million times beats a 20 s report run daily.
- mean time with `calls` above a floor (say 20): the slow individual statements users feel.
- `rows_per_call` high with small `mean_ms`: big result sets shipped to the client (a pagination or projection finding, not an index one).
- `stddev_exec_time` close to or above `mean_exec_time`: unstable; look for plan flips, lock waits, cold cache, or parameter skew before touching an index.
Also sort by `shared_blks_read` (cold I/O), `temp_blks_written` (spills), `wal_bytes` (write amplification) and `calls` (N+1).
Cache ratio per statement: `shared_blks_hit::float / NULLIF(shared_blks_hit + shared_blks_read, 0)`; a low ratio on a hot statement is a working-set or
access-path finding, a low ratio on a nightly job is normal.
Traps: the view counts since `stats_since` (each row has `stats_since`; the whole view's last reset is `SELECT stats_reset FROM pg_stat_statements_info;`, both observed on PostgreSQL 18.7, 2026-12-08), so a number from last quarter hides today's regression; constants are
normalised, so one `queryid` mixes cheap and expensive parameter values (the mean hides the tail: reproduce with a real parameter set); the module sets
`track_utility = off`, so DDL and `COPY` are absent by design; `track = 'top'` hides statements nested in functions.
Fix candidates ranked: change the statement that owns the largest `pct_total` first (rewrite, index, batch); fewer calls (N+1, cache) before a faster call.
Prove: step "Protocol D" below. Stop: when the top statement is under about 5 % of total time and nothing user-visible is slow, the workload is flat;
further tuning is hardware or architecture (hand to `prod-architect`).

## Playbook B: capture the plan of a statement you cannot reproduce

Symptom: slow in production, fast when you run it by hand.
Evidence ladder, cheapest first:
1. Same text with real parameters, as the same role, with `EXPLAIN (ANALYZE, BUFFERS, SETTINGS)` (`WAL` for writes inside a rolled-back transaction).
2. A prepared statement: `SELECT generic_plans, custom_plans FROM pg_prepared_statements;` inside the application's own session shows which kind it is
   getting; run `EXPLAIN (GENERIC_PLAN) <query with $1>` to see the generic plan without parameter values (observed on PostgreSQL 18.7, 2026-12-08: `EXPLAIN (GENERIC_PLAN)` printed `Recheck Cond: (tenant_id = $1)`).
3. `auto_explain`, only with the owner's OK and for one session or role. The module preloads the library and leaves it OFF because logged plans can carry
   bound values. Turn on narrowly as a superuser:
<!-- sql-live-superuser: auto_explain settings can only be changed by a superuser, as the text says -->
```sql
SET auto_explain.log_min_duration = '250ms';   -- plans of statements slower than this
SET auto_explain.sample_rate = 0.1;            -- explain a tenth of them
SET auto_explain.log_analyze = on;             -- costs timing on EVERY statement of the session, not only the slow ones
SET auto_explain.log_timing = off;             -- keep row counts, drop per-node clocks: most of the overhead
SET auto_explain.log_nested_statements = on;   -- statements inside functions
```
Read: the plan lines are in the server log; treat them like data (values may appear). Compare the logged plan to your manual one: a different node type
means different parameters, statistics, settings or prepared-plan kind, not "the database is random".
Stop: if no plan is capturable (role cannot, statement too fast to log), say `cannot conclude: missing plan` and give the one cheapest probe that would settle it.

## Playbook C: which resource is the statement waiting for

Symptom: elapsed time much larger than the plan's execution time, or many sessions active with low CPU.
Evidence: sample wait events several times (one sample proves nothing; ten samples a second apart show a distribution), as `app_monitor`:
```sql
SELECT wait_event_type, wait_event, count(*) AS sessions
FROM pg_stat_activity
WHERE state = 'active' AND pid <> pg_backend_pid()
GROUP BY 1, 2 ORDER BY sessions DESC;
```
Read: `Lock` -> `references/locks-vacuum-bloat.md`; `IO` (`DataFileRead`) -> access path or working set; `LWLock` buffer or WAL families -> contention on a
hot page or write rate; `Client` -> the client is slow to consume (a network or application finding, not a database one); NULL with `active` -> on CPU.
I/O by backend and context (observed on PostgreSQL 18.7, 2026-12-08, columns: backend_type, object, context, reads, read_bytes, read_time, writes, write_bytes, write_time, writebacks, writeback_time, extends, extend_bytes, extend_time, hits, evictions, reuses, fsyncs, fsync_time, stats_reset; the set changes between majors, so `SELECT * FROM pg_stat_io LIMIT 1` once to learn yours):
```sql
SELECT backend_type, object, context, reads, writes, extends, hits, evictions, fsyncs
FROM pg_stat_io
WHERE reads > 0 OR writes > 0
ORDER BY reads DESC NULLS LAST LIMIT 12;
```
Read: heavy `reads` from `client backend` on `relation` with a low `hits` share is the query path missing cache; `writes` from `client backend` (not
`checkpointer` or `background writer`) means backends are forced to write dirty buffers: checkpoint or memory pressure. Counters are cumulative: take two
snapshots and subtract; a single read says what happened since reset, not what is happening.
Per-table and per-index heat:
```sql
SELECT relname, seq_scan, seq_tup_read, idx_scan, n_tup_ins, n_tup_upd, n_tup_hot_upd, n_tup_del, n_live_tup, n_dead_tup
FROM pg_stat_user_tables ORDER BY seq_tup_read DESC LIMIT 10;

SELECT relname, heap_blks_read, heap_blks_hit, idx_blks_read, idx_blks_hit
FROM pg_statio_user_tables ORDER BY heap_blks_read + idx_blks_read DESC LIMIT 10;
```
Read: large `seq_tup_read` with many `seq_scan` and a selective workload is a missing index; a low `n_tup_hot_upd / n_tup_upd` on an update-heavy table is an
index-on-updated-column or fillfactor finding (`write-path.md`); `idx_blks_read` far above `heap_blks_read` is an index bigger than cache.

## Protocol D: the before/after measurement

A change is real when it beats the noise, not when one run looks faster. Protocol:
1. Fix the inputs: same statement text, same parameter values (record them), same role, same settings (`SETTINGS` in the plan lists non-defaults).
2. Control cache state and say which you measured. Warm: run once to load, discard, then measure N runs (N of at least 5). Cold: the server's shared buffers
   stay warm when you only drop the operating-system cache, so a cold run needs a server restart (or a fresh instance restored from a snapshot) plus an OS-cache drop on a host you control;
   otherwise report warm only, and for a first run state the cache condition as observed (`BUFFERS` `read` against `hit`), never as assumed. Never compare a cold "before" to a warm "after".
3. Primary metric the noise cannot move: buffers touched (`shared hit + read`), rows examined versus returned, temp blocks, `Heap Fetches`. Secondary: wall time.
4. State a noise bound: the spread (max minus min, or the median absolute deviation) of the N baseline runs. Claim an improvement only when the median moved by
   more than about twice that spread; otherwise report "within noise" and lean on the buffers metric.
5. Compare plan shape before and after (node types, join order), not just the time: a faster plan that is a different plan may flip back after the next `ANALYZE`.
6. Check the neighbours: snapshot the workload view before the change, apply, run the normal load for a window, diff.
```sql
CREATE TEMP TABLE pgss_before AS
SELECT userid, dbid, toplevel, queryid, calls, total_exec_time, shared_blks_read, temp_blks_written FROM public.pg_stat_statements;
-- change, run the workload, then:
SELECT a.queryid, a.calls - b.calls AS d_calls,
       round(((a.total_exec_time - b.total_exec_time) / NULLIF(a.calls - b.calls, 0))::numeric, 2) AS mean_ms_window
FROM public.pg_stat_statements a JOIN pgss_before b USING (userid, dbid, toplevel, queryid)
WHERE a.calls > b.calls ORDER BY a.total_exec_time - b.total_exec_time DESC LIMIT 15;
```
7. Write down what was NOT measured: production volume, skew, concurrency, write rate, replication lag. A small dataset proves shape only.
Stop: when the metric you set as the goal is met and no neighbour regressed; do not keep tuning past the goal.
