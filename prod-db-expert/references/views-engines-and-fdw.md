<!-- sql-parse -->
# Materialised views in other engines, and PostgreSQL foreign data wrappers

Depth for `views-and-materialisation.md` (PostgreSQL, read first: the staleness contract and refresh-cost questions there apply to every engine below) and for the engine files `mysql.md`, `sqlserver.md`, `clickhouse.md`, which each have a short passage this file extends without repeating. Same procedure as `SKILL.md`. Tags: `seen:` = produced on the pinned PostgreSQL 18.7 image (one container, a primary and a second database on loopback; counts exact); `doc:` = from the vendor documentation read for this file, not run (no MySQL, SQL Server or ClickHouse server was started: the SQL Server and Oracle images are off limits for this work and the others were not pulled).

## MySQL and MariaDB: no native materialised view

`doc:` the MySQL manual's FAQ answers "No" to materialised views and snapshots. The module's engine is MariaDB (`mysql.md`); its manual was not read for this file, so do not assume it differs: verify on the running server before promising either way. What replaces one is a summary TABLE plus a rule for keeping it right, chosen by the staleness contract:

| Replacement | Staleness | Cost and trap |
|---|---|---|
| The application updates the summary in the same transaction as the base write | none | every writer must do it; a missed code path silently drifts; hot summary rows serialise writers |
| A trigger on the base table updates the summary | none | runs per row inside the statement: a bulk load pays it per row; read the engine's trigger limits; an `UPDATE` that changes the grouping key needs both the old and the new group changed |
| A scheduled rebuild (the engine's event scheduler, or an external scheduler) into a new table, then a rename swap | up to one period | `doc:` check that the scheduler is on (`SHOW VARIABLES LIKE 'event_scheduler'`, not run here); a rename swap is near-instant but a long rebuild competes with the workload; the old table must not be read mid-swap by a prepared statement that cached its name |
| Change capture into another store | seconds | prod-architect's question (`oltp-vs-analytics-store`), not a fix inside this skill |

A plain view over the base table is not a substitute: `mysql.md` explains when the optimiser merges a view and when it materialises a derived table per query (the per-query temporary table is a cost, not a stored result). Say in the findings that the rebuild or trigger is the part to review and test: staleness, drift check (`COUNT`/`SUM` of the summary against the base on a closed range), and rollback (drop the table and the trigger or event).

## SQL Server: indexed views (what `sqlserver.md` leaves out)

`sqlserver.md` has the idea (stored, maintained in the same transaction) and the headline restrictions. From the vendor page "Create indexed views" (read for this file, `doc:`), the parts a review needs:
- Session settings: the view and its index must be created, and every insert, update, delete (including bulk copy, replication, distributed queries) on its base tables must run, with `ANSI_NULLS`, `ANSI_PADDING`, `ANSI_WARNINGS`, `CONCAT_NULL_YIELDS_NULL`, `QUOTED_IDENTIFIER` ON, `ARITHABORT` ON and `NUMERIC_ROUNDABORT` OFF; the optimiser also needs them right to USE the view. An old client library defaulting `ARITHABORT` OFF is a classic reason a write fails or a plan never uses the view: find the session's settings before blaming the view.
- Determinism and precision: the select list, `WHERE` and `GROUP BY` must be deterministic; a float expression is allowed only as a non-key column (a float column cannot be in the index key); implicit string-to-date conversions are non-deterministic, so convert literals with a deterministic style. `COLUMNPROPERTY(..., 'IsDeterministic')` and `'IsPrecise'` answer per column.
- Definition: `WITH SCHEMABINDING`, base tables in the same database and owned by the same owner as the view (an intact ownership chain), two-part names, no other views, no `HAVING`, no `DISTINCT`, `TOP`, `ORDER BY`, `UNION`/`EXCEPT`/`INTERSECT`, derived tables, CTEs, subqueries, outer joins, `APPLY`, window functions or self-joins, no `MIN`/`MAX`/`STRING_AGG`/`AVG`/statistical aggregates (store `SUM` and `COUNT_BIG(*)` and divide on read), a `SUM` over a nullable expression needs `ISNULL` inside. With `GROUP BY` the clustered key may use only grouped columns.
- Maintenance cost: DML on a table under many or complex indexed views gets slower, and the vendor warns a plan may fail to compile at all; test the writing statements, not only the reads. Dropping the clustered index discards the stored result and the view reverts to a plain view; dropping the view drops all its indexes.
- Use: a query need not mention the view for the optimiser to substitute it (Enterprise-class editions and Azure SQL); on other editions the query must reference the view `WITH (NOEXPAND)`. `OPTION (EXPAND VIEWS)` forbids the substitution: a lever for a plan that regressed, not a design.
- Edge: not supported over temporal (`FOR SYSTEM_TIME`) queries; partitioned base tables and partitioned indexed views are allowed.

## ClickHouse: the materialised view is an insert trigger

`clickhouse.md` states the mechanism and the backfill and chain consequences. From the vendor guide to incremental materialised views (`doc:`), additionally: with several views on one source the default runs them one after another ordered by view UUID, and `parallel_view_processing = 1` runs them in parallel with no order guarantee and faster inserts; `UNION ALL` is not supported inside a view (one view per branch writing to the same target); a CTE is re-evaluated on every insert block, not stored; a join sees only the left-most table's inserts as triggers and reads the right side in full at that moment; aggregate columns are partial states written with `-State` and read with `-Merge` (or by repeating the `GROUP BY`), and the view's `GROUP BY` should match the target's `ORDER BY` so merges collapse rows; a `Null`-engine source can feed views without storing the raw rows. Implications for a finding:
- The result is only as complete as the inserts the view saw: rows inserted before the view existed, or while it was dropped or failing, are not in the target. State the closed range that was backfilled and how it was checked.
- Updates, deletes and merges of the source never reach the target: a target that must follow corrections is a refreshable view or a rebuild, a different staleness contract (`views-and-materialisation.md`).
- Every view adds work to every insert into the source; chains multiply it. The numbers to ask for are insert latency and `system.query_log` rows for the INSERT before and after.
- Whether a failing view fails the source insert, and how partial writes look, is not settled by the pages read: verify on the running version, as `clickhouse.md` says, before promising atomicity.

## PostgreSQL foreign data wrappers (`postgres_fdw`)

A foreign table reads another server's table at query time: no copy, no staleness, and the remote's availability and speed become yours. Seen (loopback, a remote table of 200,000 rows with 50 groups, the wrapper created by the instance's superuser; the pinned image carries the extension files, and the module's app roles were not tried: creating it needs privileges they probably lack, so on the module it is a gap row, not something to run):

<!-- sql-live-skip: creating the wrapper reaches another server and needs a superuser, so it is a template for an owner and never run by the lane -->
```sql
-- template (skipped by the lane: placeholders); run by an owner, not by app roles
CREATE EXTENSION postgres_fdw;
CREATE SERVER <remote_server> FOREIGN DATA WRAPPER postgres_fdw OPTIONS (host '<remote_host>', port '<port>', dbname '<remote_db>');
CREATE USER MAPPING FOR CURRENT_USER SERVER <remote_server> OPTIONS (user '<remote_user>');
CREATE FOREIGN TABLE <foreign_table> (id int, grp int, v text) SERVER <remote_server> OPTIONS (table_name '<remote_table>');
```

- Pushdown is the whole performance story; read `EXPLAIN (VERBOSE, COSTS OFF)` and its `Remote SQL:` line. Seen pushed to the remote: a `WHERE` on a column, `GROUP BY` with `count(*)`, `ORDER BY ... LIMIT 5` (the remote did the sort and sent 5 rows), and built-in immutable functions in a filter (`md5(v)`, `lower(v)`). Seen NOT pushed: a join between a small local table (100 rows) and the foreign one: the plan was a Hash Join whose remote side was `SELECT id, v FROM public.big` with no condition, so the whole remote table crossed the wire. A join of two foreign tables of one server may be pushed (not run here); for a local-to-foreign join, bring the small side's keys into the remote filter (a literal list, a parameterised query) or move the data.
- Statistics: before any `ANALYZE` of the foreign table the planner guessed 6 rows for a filter that matched 4,000; after `ANALYZE <foreign_table>` (it samples over the wire) it estimated 3,697. Seen: setting the server options `fetch_size` and `use_remote_estimate` was accepted and moved the estimate to 3,947. `doc:`, not verified here: `use_remote_estimate` asks the remote for estimates at plan time (extra round trips per planning) and `fetch_size` sets rows per fetch; test both before recommending them.
- Failure modes, seen: a remote table renamed made every query fail with `relation "public.big" does not exist` and a `CONTEXT: remote SQL command: EXPLAIN SELECT ...` line, so the remote's schema changes are your outages and the error text names the remote statement. A write inside a local transaction that was rolled back left the remote unchanged (count 0): the wrapper participates in the local transaction's rollback. Not run: remote server down or slow (a connection timeout and a statement that holds a local lock while waiting on the remote), a distributed commit failing between the two (whether a crash between the two commits can leave one side committed was not checked: do not promise atomicity across servers), credentials and `sslmode` in the user mapping.
- When to say no: a hot OLTP path that waits on a remote, or a report that joins big sets across the wire. The fix class is "move or copy the data" (`views-and-materialisation.md` for a local summary, `oltp-vs-analytics-store` for a store), and the foreign table stays for small lookups and migrations.
