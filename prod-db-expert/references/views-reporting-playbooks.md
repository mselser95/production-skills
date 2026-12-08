<!-- sql-parse -->
# Views, summaries and reporting playbooks (PostgreSQL 18)

Depth for the cases `views-and-materialisation.md`, `analytics.md` and `view-and-analytics-patterns.md` leave short. Read those first for vocabulary. The staleness
contract of a materialised or summary table is specified once, in the repo's `prod-new/modules/cache-patterns/patterns/contracts/materialized_view.md` (staleness
measured from source commit time, atomic publish of data and watermark); a design here points at it and states its own numbers, it does not restate the rules.

## Playbook A: a view is slow, or slower than the query it wraps

Symptom: `SELECT ... FROM v WHERE k = $1` is slow though the same query written out is fast.
Evidence: `EXPLAIN (ANALYZE, BUFFERS)` of both forms; the view body from `SELECT pg_get_viewdef('app.v'::regclass, true);`.
Read: a plain view is only a stored query that is expanded in place, so the planner can usually push your predicate inside it. Push-down stops at: `DISTINCT ON`, `LIMIT`,
`OFFSET`, window functions where the predicate is not on the partition key, set operations in some forms, aggregates where the predicate is on an aggregate result, `SECURITY BARRIER`
views (leakproof functions only may run before the view's own filters), and volatile functions. Layered views (a view of a view of a view) multiply joins that a flat query would drop.
Fixes ranked: remove the barrier by moving the filter key into the view's partition or grouping key; reduce layers (one view per purpose, no view over a view just to rename columns);
`security_invoker = true` (PG 15 and later; observed on PostgreSQL 18.7, 2026-12-08: `CREATE VIEW ... WITH (security_invoker = true)` succeeded) so the caller's privileges and row-level security apply instead of the owner's, then recheck the plan since policies add filters;
`LATERAL` or a function-style parameterised query when the view cannot expose its filter; a materialised view when the cost is the aggregate and not the filter.
Prove: plan of the view query equals, in node types and buffers, the plan of the inlined query; row set equal on a sample.
Stop: if the view is a model shared by many teams and every change breaks someone, a table at a stable name decouples them (`views-and-materialisation.md`, "When a view should become a table").

## Playbook B: updatable views and writes through a view

Symptom: an `UPDATE`/`INSERT` on a view fails ("not automatically updatable") or silently moves rows out of the view.
Read: a simple view (one base table, no `DISTINCT`, aggregates, `GROUP BY`, `LIMIT`, set operations, window functions) is automatically updatable; views with joins need `INSTEAD OF` triggers.
Without `WITH CHECK OPTION` an `INSERT` or `UPDATE` through the view can create a row the view then no longer shows.
```sql
CREATE VIEW app.open_orders WITH (security_invoker = true) AS
  SELECT id, tenant_id, status, total FROM app.orders WHERE status = 'open'
  WITH LOCAL CHECK OPTION;
```
`LOCAL` checks only this view's condition; `CASCADED` (the default for the plain keyword) also checks the views beneath it. Fixes ranked: automatic updatability with `CHECK OPTION`;
an `INSTEAD OF` trigger for a join view (cost: row-by-row logic you now own, and `RETURNING` support depends on the trigger); write to the base table and keep the view read-only.
Prove: a negative test per rule (an insert violating the condition fails; an update moving a row out of the view fails). Hand schema-contract questions to `prod-review`.

## Playbook C: materialised view refresh is slow, blocks readers or never finishes

Symptom: `REFRESH MATERIALIZED VIEW` takes a lock that stops reads, or runs for hours, or readers see data older than the product promised.
Evidence:
```sql
SELECT matviewname, ispopulated, hasindexes FROM pg_matviews WHERE schemaname = 'app';
SELECT pid, wait_event_type, wait_event, now() - query_start AS running, left(query, 80)
FROM pg_stat_activity WHERE query ILIKE 'refresh materialized view%';
```
Read: plain `REFRESH` takes `ACCESS EXCLUSIVE` and rebuilds everything: readers wait. `REFRESH ... CONCURRENTLY` builds the new contents on the side and applies a diff, so readers keep
working, but it needs at least one UNIQUE index on the view that covers all rows (not partial, not on an expression), the view must already be populated, and it costs more time and
temporary space than a plain refresh; it CAN run inside a transaction block (observed on PostgreSQL 18.7, 2026-12-08: `BEGIN; REFRESH MATERIALIZED VIEW CONCURRENTLY ...; COMMIT;` succeeded), unlike `CREATE INDEX CONCURRENTLY`, which fails there with `cannot run inside a transaction block`; it also refuses an unpopulated view (`CONCURRENTLY cannot be used when the materialized view is not populated`) and a view whose only unique index is partial (`HINT: Create a unique index with no WHERE clause`). Time grows with the view's size, not with the change volume.
Fixes ranked: add the unique index and use `CONCURRENTLY`; refresh less often if the staleness budget allows; shrink the view (aggregate coarser, keep only the recent window and union the
recent live tail at query time); move to incremental maintenance (Playbook D) when refresh time approaches the staleness budget; schedule the refresh outside the peak.
Prove: reader latency during a refresh (measure with the refresh running), refresh duration versus the staleness budget, row-set equality between view and its defining query after a refresh.
Stop: a refresh that cannot finish inside its own period is the signal to leave the primary: `analytical-query-execution` then `oltp-vs-analytics-store` (`prod-architect`).

## Playbook D: maintain a summary table by hand

Symptom: the aggregate is too big to recompute and the staleness budget is seconds to minutes.
Two designs, with the failure each hides:
1. Trigger-maintained: a trigger on the base table adds the delta to the summary row in the same transaction. Exactly consistent, but every writer updates the same summary rows (row-lock
   contention on hot keys), the trigger runs for every row, and a bulk load pays it per row. Mitigate with a statement-level trigger over transition tables, or by writing deltas to an
   append-only table and folding them in batches.
2. Change-log apply: writers append to a log (or the `outbox`, `prod-new/modules/db-postgres/db/outbox`), a single worker folds batches into the summary and records a watermark in the same
   transaction as the update, so a retry never double counts (make the fold idempotent per batch).
The late-commit horizon problem: a worker that reads "rows with id above the last seen" can skip a row whose transaction committed AFTER a later id was already read (ids and timestamps
are assigned before commit, not at it). Fixes, safest first: a single sequencer that stamps a publish number after commit and a worker that reads by that number; or a safety lag, reading
only rows older than the longest transaction you tolerate, with the lag stated in the staleness contract. That bound must come from `transaction_timeout` (set per role or per session; observed on PostgreSQL 18.7, 2026-12-08: it is a user-level setting, default 0 = off, and a session that exceeded it was terminated with `FATAL: terminating connection due to transaction timeout`). `statement_timeout` and `idle_in_transaction_session_timeout` do NOT bound a transaction's length: a transaction of four 1 s statements committed under a 2 s limit on both. Lag below `transaction_timeout` is safe for writers that obey it; with it off there is no bound and the lag is a guess.
```sql
SELECT id, payload FROM app.event_log
WHERE id > $1 AND created_at < now() - interval '30 seconds'
ORDER BY id LIMIT 1000;
```
The lag is a guess about transaction length, so the check below is the real defence; comparing raw `xmin` values is not a substitute (32-bit, wraparound-prone).
Prove: after a run of concurrent writers with random commit delays, summary equals a full recompute (a comparison query: `SELECT ... EXCEPT SELECT ...` in both directions returns zero rows).
Stop: if exactness under concurrency is a requirement and the design is growing, it is an architecture question (`prod-architect`: stream or CDC into an analytics store).

## Playbook E: running totals, moving windows and ties

Symptom: a running total is wrong when two rows share the ordering value, or a window query is slow.
Evidence: the query; `EXPLAIN` for `WindowAgg` and a `Sort` below it; check for duplicates in the ORDER BY key.
Read: with `ORDER BY` and no frame clause the default frame is `RANGE BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW`, which treats ties as one group, so tied rows show the same total.
```sql
SELECT day, amount,
       sum(amount) OVER (ORDER BY day, id ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS running,
       avg(amount) OVER (ORDER BY day ROWS BETWEEN 6 PRECEDING AND CURRENT ROW) AS avg_7_rows,
       sum(amount) OVER (ORDER BY day RANGE BETWEEN INTERVAL '6 days' PRECEDING AND CURRENT ROW) AS sum_7_days
FROM app.daily;
```
`ROWS` counts physical rows (a gap in days shrinks the real span); `RANGE` with an interval counts by value; `GROUPS` counts peer groups. Add a unique tiebreaker to `ORDER BY` for a deterministic total.
Cost: windows with the same `PARTITION BY` and `ORDER BY` share one `Sort` even when their frames differ (observed on 18.7), but each distinct window definition, frame included, is its own `WindowAgg` node, and a different ordering adds another `Sort`; an index that matches partition then order removes the sort.
Other shapes: `FILTER (WHERE ...)` on aggregates instead of several scans or `CASE`; `GROUPING SETS`, `ROLLUP`, `CUBE` for subtotals in one pass (use `GROUPING()` to tell a subtotal NULL from a data
NULL); `percentile_cont(0.95) WITHIN GROUP (ORDER BY x)` reads and sorts the whole group, so pre-aggregate or use a sketch for dashboards; `count(DISTINCT x)` sorts or hashes the column:
approximate counts need an extension (`hll`, `datasketches`) and are not in the base image, so state them as a gap when they are not installed.
Time buckets: `date_bin('15 minutes', ts, TIMESTAMPTZ '2000-01-01')` for fixed widths; `date_trunc` for calendar units; `generate_series` left-joined for gap filling.
Prove: totals equal an independent calculation on a small sample including a tie case; the plan has one sort per distinct window.

## Playbook F: analytics on the OLTP store, and when to stop

Symptom: reports degrade the primary's latency; someone asks for a read replica or a warehouse.
Evidence: `pg_stat_statements` ordered by total time filtered to the reporting role or query pattern; `wait_event_type = 'IO'` and cache hit ratio during reports; the report's buffers per run.
Fixes ranked, cheapest first: an index or rewrite (`planner-playbooks.md`); a pre-aggregated table or materialised view with a stated staleness (Playbooks C and D);
partition by time so reports prune and old data drops cheaply (`partitioning.md`); on the Timescale variant, hypertables with compression and continuous aggregates (`analytics.md`, the Timescale
section: continuous aggregates refresh by policy, real-time aggregation unions the not-yet-materialised tail, compression makes old chunks read-only-ish and costs updates); per-role limits
(`statement_timeout`, `work_mem`, `max_parallel_workers_per_gather`) so a report cannot starve OLTP.
A read replica takes the reads and brings replication lag, a hot-standby conflict cancel policy (`max_standby_streaming_delay`) and one more thing to fail over: whether to add one, a warehouse,
or a columnar store is a decision for `prod-architect` (cards `analytical-query-execution`, `oltp-vs-analytics-store`, `shared-storage-replicas-for-relational-primary`); this skill supplies the
evidence: report share of total time, buffers per run, the staleness the readers accept.
Prove: OLTP p99 latency during a report run, before and after the chosen change; report runtime; staleness measured against the contract.
Stop: at the evidence block above; the topology choice and its reversal triggers belong to `prod-architect`.
