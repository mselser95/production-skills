<!-- sql-parse -->
# Query rewrites (PostgreSQL)

Rewrite only after the plan names the cause. A rewrite must return the same rows: compare counts and a checksum on the same parameters (e.g. `SELECT count(*), sum(hashtext(id::text)) FROM (<query>) q;`) before comparing timing.

## Sargability: let the index see the column

- Function on the column defeats a plain index: `WHERE date(created_at) = '2026-12-01'` becomes `WHERE created_at >= '2026-12-01' AND created_at < '2026-12-02'`. Or build an expression index with the identical expression.
- Arithmetic on the column: `WHERE qty + 1 > 5` becomes `WHERE qty > 4`.
- Implicit cast on the column: comparing a `bigint` or `int` column to a `numeric` parameter or literal (`WHERE id = 77.0`) casts the column and disables the index, as does a `char(n)` parameter against a `varchar` column; a `text` parameter against `varchar` is harmless, and `text` against an integer column is an error, not a slow plan (observed on PostgreSQL 18.7, 2026-12-08). Cast the parameter, not the column; make the application bind the column's type. The plan shows the cast in the `Filter` or `Index Cond` text.
- Leading wildcard `LIKE '%x'` cannot use a B-tree; use a trigram GIN index (extension not in the module: report the gap) or redesign.
- `OR` across different columns: rewrite as `UNION ALL` of two indexed branches (add a condition to the second branch so rows do not repeat), or rely on a BitmapOr when both branches have indexes.
- `col <> x` and `NOT IN` rarely use indexes.
- Case-insensitive match: `lower(col) = lower($1)` with an expression index.

## Pagination: keyset, not OFFSET (CONTRACT CHANGE)

This changes the API (cursor, not page number): keep both paths until clients move; rollback is serving OFFSET again. Try an index first when it alone meets the target, then check the plan shape. Measured once (200k rows): an `(customer_id, created_at DESC)` index cut `OFFSET 4000` from about 20 to 6 ms, via a bitmap scan plus top-N sort, not an ordered scan, since `status IN (...)` stayed a filter; keyset took 0.1 ms. An ordered scan needs equality and sort columns leading AND the other predicate covered (partial index, or the column in the key). Timings illustrative.

`OFFSET n` reads and discards n rows per page and the result shifts under concurrent writes.
Keyset form, with a unique tie-breaker in the sort and a matching index on `(created_at, id)`:
```sql
SELECT * FROM events
WHERE (created_at, id) < ($1, $2)
ORDER BY created_at DESC, id DESC
LIMIT 50;
```
The first page omits the WHERE. Row-value comparison uses the index when the sort directions are uniform. For "jump to page N" keyset cannot serve: keep OFFSET only for shallow depth.

## EXISTS, IN, joins

- `EXISTS (SELECT 1 FROM c WHERE c.p = p.id)` plans as a semi join: the right form for "has at least one"; no duplicates.
- `IN (subquery)` is also planned as a semi join; equal to EXISTS in modern versions. `NOT IN` is different: a NULL in the subquery makes it return nothing and blocks the anti join; use `NOT EXISTS`.
- A plain `JOIN` to a one-to-many table multiplies rows and then needs `DISTINCT`: use EXISTS instead when the child columns are not returned.
- Drop a left join with unused columns only if it is provably one-to-one (unique constraint); otherwise row counts change.

## Top-N per group

Window form (reads everything in the group): `SELECT * FROM (SELECT *, row_number() OVER (PARTITION BY g ORDER BY ts DESC) AS rn FROM t) x WHERE rn <= 3;`.
When groups are many and N small, a lateral join with an index on `(g, ts DESC)` reads only N rows per group:
```sql
SELECT g.id, l.*
FROM groups g
CROSS JOIN LATERAL (SELECT * FROM t WHERE t.g = g.id ORDER BY ts DESC LIMIT 3) l;
```
Latest row per key only: `SELECT DISTINCT ON (g) * FROM t ORDER BY g, ts DESC;` (needs the `ORDER BY` to start with the DISTINCT ON expressions; index `(g, ts DESC)` makes it fast).

## Correlated subqueries and N+1

A scalar subquery in the SELECT list that runs per row shows as a SubPlan with large `loops`. Rewrite as a join with an aggregate computed once
(`LEFT JOIN (SELECT p, count(*) c FROM child GROUP BY p) a ON a.p = p.id`), or a lateral join when it needs a limit.
N+1 from the application (high `calls`, low `mean_exec_time` in `public.pg_stat_statements`): fetch with one `WHERE id = ANY($1)` (array parameter) or a join; batch inserts with multi-row `VALUES` or `COPY`; batches of hundreds to low thousands.

## CTE semantics

Since PostgreSQL 12 a non-recursive CTE referenced once is inlined; a CTE referenced twice, or containing a data-modifying statement,
is computed once as a barrier. `WITH x AS MATERIALIZED (...)` forces the barrier (use when it is expensive and reused);
`WITH x AS NOT MATERIALIZED (...)` forces inlining (use when a predicate should be pushed into it). A materialised CTE has no statistics
and no indexes: a big one joined repeatedly is a classic bad plan.

## Upserts and write patterns

- `INSERT ... ON CONFLICT (key) DO UPDATE SET ...` is atomic and needs a unique index on `key`; `DO NOTHING` for idempotent loads. A concurrent-safe alternative to select-then-insert.
- A statement that updates a row to the same values still writes a new row version: add `WHERE t.col IS DISTINCT FROM EXCLUDED.col` to skip no-ops and cut bloat.
- Bulk load: `COPY` or multi-row inserts in one transaction; secondary indexes after the load on a new table.
- Queue consumption: `FOR UPDATE SKIP LOCKED` (card `queue-in-the-database`).

## Long transactions

A transaction open for minutes holds back vacuum's cleanup horizon (bloat across ALL tables), keeps its locks, and can fail with serialization errors at stricter isolation (card `isolation-level-choice`). Keep transactions to the work; no user think-time or
network calls inside; the module's `idle_in_transaction_session_timeout` (10 s for `app_rw`) already ends offenders: if it fires, fix the application, do not raise it.

## Other shape fixes

- `SELECT *` hides index-only scans and ships wide columns (TOASTed values are fetched only if selected): list the columns.
- `count(*)` on a large table scans; if approximate is enough, use a maintained counter or `reltuples`, and say so.
- `UNION` sorts to deduplicate; use `UNION ALL` when duplicates are acceptable.
- `DISTINCT` hiding a join fan-out: find the fan-out.
