<!-- sql-parse -->
# Views, materialized views, summary tables

Order of preference comes from the cards: `analytical-query-execution` (partition by time and keep a narrow summary table before a new engine) then
`oltp-vs-analytics-store` (separate engine fed by `change-data-capture` when scans hurt transactional latency). No card covers matview mechanics: that is this file.

## Plain views

A view is a stored query; the planner inlines it, so it costs nothing by itself and is as fast as the same query written out.
Pitfalls: whether an outer filter reaches inside a view depends on its shape (a `LIMIT` blocks it; filters on grouping or partition columns can pass): read the plan and see whether the filter sits inside the view's node or after it; stacking views multiplies joins the planner may not simplify;
`SELECT *` in a view freezes the column list at creation time.
Security: by default a view runs with the privileges of its OWNER, so it can expose rows the caller could not read. In PostgreSQL 15 and later
`CREATE VIEW v WITH (security_invoker = true) AS ...` checks the caller's privileges and row-level security instead. Use `security_barrier = true`
when a view is a row filter for untrusted callers (it stops leaky functions from seeing rows before the filter); it can cost plan quality.
Under the module, objects live in schema `app` owned by `app_owner`; grant SELECT on the view to `app_ro`, do not grant the base table when the view is the contract.

## Materialized views

A stored result, refreshed on demand:
```sql
CREATE MATERIALIZED VIEW app.daily_sales AS
  SELECT date_trunc('day', created_at) AS day, shop_id, sum(total) AS revenue, count(*) AS orders
  FROM app.orders GROUP BY 1, 2;
CREATE UNIQUE INDEX daily_sales_pk ON app.daily_sales (day, shop_id);
REFRESH MATERIALIZED VIEW CONCURRENTLY app.daily_sales;
```
Module fact (measured): as `app_migrator` the CONCURRENTLY refresh fails with "permission denied to create temporary tables", because the module revokes ALL on the database from PUBLIC, which removes TEMP. Fix, by a superuser or the owner: `GRANT TEMPORARY ON DATABASE <db> TO app_migrator;`. Record a `module` gap row. CONCURRENTLY itself is allowed inside a transaction block (measured).
- Plain `REFRESH MATERIALIZED VIEW` can block readers for the whole rebuild (the REFRESH page warns of it).
- `CONCURRENTLY` needs at least one unique index on plain columns (no expression, no WHERE), and an already populated view; it computes the new result, diffs it, and applies the changes, so readers continue. It is slower, writes more.
- Every refresh recomputes the whole query: cost grows with source size, not with change size. Measure refresh time and the load it puts on the primary; schedule off-peak; a refresh that approaches the schedule interval means the design has failed.
- Staleness contract: write down the maximum age the product accepts, who refreshes, and what happens when a refresh fails (readers see the old data; alert on `now() - last refresh`). Record the refresh time in a one-row table, as the view itself carries none.
- Indexes on the materialized view are yours to create, for the queries that read it.
- Only one refresh at a time may run against a given materialized view, even with `CONCURRENTLY`.

## Dependencies and migrations

Dropping or altering a column used by a view fails (or requires `CASCADE`, which silently drops dependent views). Check before a change:
```sql
SELECT DISTINCT v.oid::regclass AS dependent_view
FROM pg_depend d JOIN pg_rewrite r ON r.oid = d.objid JOIN pg_class v ON v.oid = r.ev_class
WHERE d.refobjid = 'app.orders'::regclass AND v.oid <> d.refobjid;
```
Migration rule: never `DROP ... CASCADE` in a migration; drop and recreate the dependents explicitly, in one transaction, and keep the view
definitions in version control as migration files. `CREATE OR REPLACE VIEW` may add columns at the end only. Matview definitions cannot be altered: drop and recreate (readers are cut during the swap); for zero downtime create `daily_sales_v2`, switch readers, drop the old.

## Incremental maintenance by hand

When a full refresh is too slow or staleness must be minutes: a summary TABLE updated from the facts.
1. Trigger-fed: an AFTER INSERT trigger upserts into the summary (`INSERT ... ON CONFLICT (key) DO UPDATE SET total = summary.total + EXCLUDED.total`). Exact and immediate, but adds write latency, makes hot rows into contention points (many writers on one summary row serialise), and must handle updates and deletes too. Fits low write rates.
2. Job with a watermark: a table `summary_state(name, watermark)`; each run aggregates rows with `id > watermark` (or `updated_at` with a safety lag for late rows) into the summary in one transaction that also advances the watermark. Idempotent by construction when the aggregate step and the watermark move together; late-arriving or updated rows need a reprocess window or a correction path: state which.
3. Log-based: feed from the change stream (card `change-data-capture`) into a separate store.
Always include a reconciliation query: recompute from the facts for a sample day and compare to the summary; run it in CI or on a schedule. A summary without a check drifts silently.
TimescaleDB offers continuous aggregates for this on time-series data (see `analytics.md`).

## When a view should become a table

- The read query still takes seconds after indexing and the source is large and mostly append-only: summary table or matview.
- Several consumers need the same expensive result with the same staleness: one materialisation.
- The shape is a contract with another team and the base tables are about to change: a table (or view) at a stable name decouples them.
- Keep a plain view when the cost is small and freshness matters more.
- Move to a replica or an analytical store when the problem is load on the primary, not the query: card `oltp-vs-analytics-store`.
