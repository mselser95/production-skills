<!-- sql-parse -->
# Planner and index playbooks (PostgreSQL 18)

Each playbook: symptom, evidence, how to read it, fixes ranked by cost and risk, the proof, when to stop. Companions: `plan-reading.md` (node vocabulary),
`statistics-and-planner.md`, `indexing.md`, `join-strategies.md`, `query-rewrites.md`. Plan as `app_ro` (reads) or `app_rw` inside `BEGIN ... ROLLBACK` (writes).

## Playbook A: where the time really is in a plan

Symptom: a plan with twenty nodes and no obvious culprit.
Evidence: `EXPLAIN (ANALYZE, BUFFERS, SETTINGS, WAL) <stmt>;` (add `WAL` only for writes; `BUFFERS` is automatic in 18, observed on PostgreSQL 18.7, 2026-12-08: `EXPLAIN (ANALYZE) SELECT * FROM pg_class WHERE relname = 'pg_class';` printed `Buffers: shared hit=3` and a `Planning:` buffers line; a query that touches no table, such as `SELECT 1`, prints none).
Read, in this order:
1. Exclusive time of a node = its `actual time` (the second number, per loop) times `loops`, minus its children's. A node under `Nested Loop` runs once per outer row:
   a 0.05 ms inner of 200 000 loops is 10 s. The inclusive number at the root always blames the top.
2. Where rows explode: walk down from the root and note the first edge where `actual rows` times `loops` jumps by an order of magnitude (a join fan-out or a lost filter).
   A fan-out that the query then collapses with `DISTINCT` or `GROUP BY` is the join to fix (`query-rewrites.md`).
3. `Rows Removed by Filter` and `Rows Removed by Index Recheck` against rows returned: work done to throw rows away; in an Index Scan, a high ratio also means the index
   key does not carry the predicate (`Filter:` instead of `Index Cond:`).
4. Buffers: `shared hit` is cache, `read` is a call to the OS; `dirtied` and `written` on a read query mean hint-bit setting or a cold-start effect; `temp read/written` is a spill.
   In PG 18 an index scan also prints `Index Searches: N` (observed on PostgreSQL 18.7, 2026-12-08: `Index Searches: 1` on a plain btree lookup); more than 1 on a single probe means the scan walked the index several times (skip scan, or a long `IN` list).
5. `Planning Time` against `Execution Time`: planning over a few ms on a sub-ms query means too many partitions, a huge `IN` list, or too many joins (Playbook F).
6. Parameterised paths: an inner scan showing a parameter from the outer row (`Index Cond: (b.a_id = a.id)` under a nested loop) is the planner's way of pushing the join
   key into the inner side; that is good when the outer is small and wrong when the outer estimate was too low.
Fixes: whichever node the steps above name; do not tune the slowest-looking node when the cause is a bad estimate upstream (Playbook B).
Prove: the same plan read after the change; exclusive time of the named node dropped and no other node grew.
Stop: when the remaining time is network or client (`SERIALIZE` shows the cost of producing the result) or plain data volume: hand to materialisation (`views-and-materialisation.md`) or `prod-architect`.

## Playbook B: the estimate is wrong

Symptom: first deep node off by 10x or more; plan flips after `ANALYZE`.
Evidence:
```sql
SELECT attname, n_distinct, null_frac, correlation, most_common_vals, most_common_freqs, histogram_bounds
FROM pg_stats WHERE schemaname = 'app' AND tablename = 'orders' AND attname IN ('status', 'created_at');

SELECT s.relname, c.reltuples::bigint AS planner_rows, s.n_live_tup, s.n_mod_since_analyze, s.last_autoanalyze
FROM pg_class c JOIN pg_stat_user_tables s ON s.relid = c.oid WHERE s.relname = 'orders';

SHOW default_statistics_target;
```
Read, by shape of the error:
- `planner_rows` far from `n_live_tup`, or `n_mod_since_analyze` large: stale statistics, typical after a bulk load or restore. `ANALYZE app.orders;` (cheap, reversible).
- A value in neither MCV nor histogram resolution: the target is too low for a skewed column. `n_distinct` far below the real count on a big table is the usual sample-size signature.
- `correlation` near 0 on a column you range-scan: index range scans become random heap reads; the planner knows and prefers a bitmap or seq scan, correctly.
- Two filters on related columns each estimated alone (city and zip, tenant and status): the product is too small. Extended statistics.
- A function or expression in the predicate: no statistics for it unless an expression index or extended statistic on the expression exists.
- A partitioned parent: autovacuum does not analyze it; analyze it yourself or join estimates use defaults.
Fixes ranked: `ANALYZE` first; raise the target for the one column (`ALTER TABLE app.orders ALTER COLUMN status SET STATISTICS 500;` then `ANALYZE`; the global
`default_statistics_target` is the blunt version: it raises analyze time and planning time for every column, so change it only when many columns need it);
extended statistics (`CREATE STATISTICS s (dependencies) ON city, zip FROM app.addresses;`, then `ANALYZE`; start with the one kind that matches the symptom: observed on PostgreSQL 18.7, 2026-12-08, adding `mcv` to the list left a functionally dependent pair at an estimate of about 2 rows where `dependencies` alone gave about 199 of 200 actual, see `statistics-and-planner.md`); an expression index
(its statistics are gathered, and the index may serve the predicate); then a query rewrite that hides the correlation (a join through a lookup table).
Risks: a higher target lengthens `ANALYZE` and slightly planning; extended statistics can still be wrong for ranges; any fix must be re-checked after the next autovacuum analyze.
Prove: estimated versus actual rows at the first node now within about 2x to 3x, and the plan shape is the intended one; re-run after a fresh `ANALYZE` to confirm it persists.
Stop: if the estimate cannot be made right (heavy skew plus joins), accept a hint-like structural rewrite (CTE with `MATERIALIZED`, split query), and note it as debt; no planner hints exist in core.

## Playbook C: index design for one query

Symptom: seq scan or wide index scan on a selective predicate; sort or `Heap Fetches` dominating.
Evidence: the plan, the predicates, ORDER BY, the columns selected, `pg_stats` for each, table size, write rate (`n_tup_ins + n_tup_upd + n_tup_del` in `pg_stat_user_tables`).
Design by this order (reasons in `indexing.md`): equality columns first, then the range or the sort column (one of them), then `INCLUDE` columns only to enable an index-only scan.
```sql
-- WHERE tenant_id = $1 AND status = $2 AND created_at >= $3 ORDER BY created_at DESC LIMIT 50
CREATE INDEX CONCURRENTLY orders_tenant_status_created ON app.orders (tenant_id, status, created_at DESC);
-- partial: only the hot subset, smaller and cheaper to write
CREATE INDEX CONCURRENTLY orders_open_created ON app.orders (tenant_id, created_at DESC) WHERE status = 'open';
-- covering: lets the plan skip the heap, but only if the visibility map is current
CREATE INDEX CONCURRENTLY orders_tenant_created_cov ON app.orders (tenant_id, created_at) INCLUDE (total);
```
PostgreSQL 18 adds btree skip scan (observed on PostgreSQL 18.7, 2026-12-08: on `(a, b)` with 5 distinct `a` values, `WHERE b = 777` used an Index Only Scan with `Index Cond: (b = 777)` and `Index Searches: 6`): a multicolumn index can serve a query that omits an EARLY equality column when that column has few distinct values (it jumps
between values). It is a rescue for a missing predicate, not a design target: the plan shows many `Index Searches`; an index led by the column you do filter on is still faster.
Index-only scans: the plan must say `Index Only Scan` with `Heap Fetches` near 0; a high count means the visibility map is stale (`VACUUM app.orders;`), not that the index is wrong.
Other access methods, when the btree is the wrong tool:
- BRIN: append-mostly table where the column follows physical order (`correlation` near 1). Size in kilobytes; `pages_per_range` trades size for precision; rows inserted out of order degrade it
  until it is re-summarised; it only narrows, the plan still rechecks.
- GIN: arrays, jsonb containment, full text. Writes go to a pending list first (`fastupdate`), flushed in bulk by vacuum or when the list exceeds `gin_pending_list_limit`: insert latency spikes
  show up as the occasional slow write, and reads scan the pending list too. Fixes: `gin_clean_pending_list`, a smaller limit, or `fastupdate = off` when steady latency matters more than throughput.
- GiST/SP-GiST: ranges, geometry, nearest-neighbour ordering; exclusion constraints.
- Hash: equality only, no ordering, rarely smaller or faster than btree in practice; measure before choosing.
Several single-column indexes versus one multicolumn: the planner can combine singles with `BitmapAnd`/`BitmapOr`, which is fine for ad hoc filters and poor for a hot
query with a sort and a limit, where one ordered multicolumn index returns the first rows without reading the rest.
When NOT to index: the predicate matches a large share of rows (the planner will ignore it); a table of a few thousand rows; a column updated constantly (kills HOT);
a write-heavy table where the read is rare or tolerates a second; a low-cardinality column alone (use it as a partial-index predicate or a trailing column instead).
Cost to state in every finding: size (`pg_relation_size`), write amplification (one more structure per row version), build time (`CONCURRENTLY` takes about two table scans and waits
for old transactions), rollback `DROP INDEX CONCURRENTLY`.
Prove: new plan uses it (not a guarantee), buffers dropped, write latency on the table did not move beyond the noise bound (`evidence-loop.md`, Protocol D), and an `INVALID` index
did not result (`SELECT indexrelid::regclass FROM pg_index WHERE NOT indisvalid;`).
Stop: when one more index is the fifth on a table, ask whether the access pattern should be a different table or store (`prod-architect`, card `index-and-access-path-choice`).

## Playbook D: a literal is fast, the prepared statement is slow (or the reverse)

Symptom: same SQL, different speed from the application and from a console; plans change when the same statement runs many times.
Evidence:
```sql
SELECT name, generic_plans, custom_plans FROM pg_prepared_statements;   -- run in the application's session
SHOW plan_cache_mode;
EXPLAIN (GENERIC_PLAN) SELECT * FROM app.orders WHERE tenant_id = $1 AND status = $2;
```
Read (observed on PostgreSQL 18.7, 2026-12-08: after seven executions of one prepared statement `pg_prepared_statements` showed `custom_plans = 5`, `generic_plans = 2`): a prepared statement gets custom plans (values folded in) for its first five executions; after that the planner may switch to a generic plan if its estimated cost is not
worse than the average custom plan. A generic plan is planned for an unknown value, so a skewed column (one tenant owning most rows) makes it wrong for the rare values or the common ones.
Pooling that reuses server connections in transaction mode changes when preparation happens (`connection-pooling.md`).
Fixes ranked: statistics and index that make both plans good; `ALTER ROLE app_rw SET plan_cache_mode = force_custom_plan;` or per session `SET plan_cache_mode = ...`
(cost: re-planning every call, usually microseconds to a millisecond; `force_generic_plan` is the opposite choice for planning-bound statements); split the statement into two for the skewed value.
Prove: plan under both modes with the extreme parameter values; `Planning Time` summed over calls is acceptable.
Stop: the module forbids `ALTER ROLE` as a diagnostic step; put the setting in a migration owned by the team, not in a session you cannot reproduce.

## Playbook E: queries whose shape the planner cannot rescue

Symptom: index exists, plan ignores it, or the plan is correct and still slow.
Evidence: plan; the predicate text. Shapes and fixes (more in `query-rewrites.md`):
- Function or cast on the column (`WHERE lower(email) = $1`, `WHERE created_at::date = $1`): rewrite to a range on the raw column (`created_at >= $1 AND created_at < $1 + 1`), or create an expression index on exactly that expression. On a `timestamptz` column `created_at::date` and `date(created_at)` cannot be indexed: observed on PostgreSQL 18.7, 2026-12-08, `CREATE INDEX ... (((created_at)::date))` fails with `functions in index expression must be marked IMMUTABLE` (the cast depends on the session time zone). The form that builds fixes the zone inside the expression, `(((created_at AT TIME ZONE 'UTC')::date))`, and the query must use that exact expression (observed: the plan then showed `Index Cond: (((created_at AT TIME ZONE 'UTC'::text))::date = ...)`); the range rewrite needs no index at all and is usually the better fix.
- Parameter type against the column type (observed on PostgreSQL 18.7, 2026-12-08, indexed `bigint` and `varchar(20)` columns): a `text` parameter against `varchar` is harmless, the plan is `Index Cond: ((code)::text = 'c77'::text)` (a binary-compatible relabel, the index is used); an `int` parameter against `bigint` is harmless (`Index Cond: (id = 77)`); a `numeric` parameter or literal such as `77.0` against `bigint` casts the COLUMN (`Filter: ((id)::numeric = 77.0)`, a seq scan); a `char(n)` parameter against `varchar` casts the column to `bpchar` (seq scan); a `text` parameter against `bigint` does not plan at all (`operator does not exist: bigint = text`). Read the cast in `Index Cond` versus `Filter`: a cast shown in `Filter` on the column side is the finding; fix the parameter type in the client.
- `OR` across columns: the planner may use a `BitmapOr` of two indexes; if not, a `UNION ALL` of two indexed queries with a guard to avoid double counting.
- `NOT IN (subquery)` with a possible NULL returns nothing and cannot become an anti join: use `NOT EXISTS`.
- Leading wildcard `LIKE '%x'`: a btree cannot serve it; use `pg_trgm` GIN/GiST, or a reversed-text expression index for a suffix match.
- `OFFSET n` pagination reads and discards `n` rows: keyset pagination on the sort key (CONTRACT CHANGE; keep both until clients move).
- `SELECT DISTINCT` or `GROUP BY` added to silence duplicates: find the fan-out, replace the join with `EXISTS` or a pre-aggregated subquery.
- Correlated scalar subquery per row: `LEFT JOIN LATERAL (... LIMIT 1)` or a pre-aggregated join; for top-N per group use `LATERAL` with the index on the group key and sort key.
- CTE: since PG 12 (the version is from memory; observed on PostgreSQL 18.7, 2026-12-08: a once-used CTE was inlined into an `Index Scan` on the filter, while `AS MATERIALIZED` gave a `CTE Scan` with a post-filter) a side-effect-free CTE used once is inlined; one used twice, or marked `MATERIALIZED`, is a fence that blocks predicate push-down; `NOT MATERIALIZED` lifts it, `MATERIALIZED` is the deliberate fence for an expensive reused subresult.
- A thousands-long `IN (...)` list: parse and plan time grow with the list. Send one array: `WHERE id = ANY($1::bigint[])`, or join to `unnest($1::bigint[])`; for tens of thousands, load into a temp table and join. PG 18 rewrites an `OR` chain of equalities into array form (observed on PostgreSQL 18.7, 2026-12-08: `id = 1 OR id = 2 OR id = 3` gave `Index Cond: (id = ANY ('{1,2,3}'::integer[]))`), but the array form is the safe habit.
- `UNION` where `UNION ALL` is meant: the sort or hash for de-duplication.
```sql
SELECT o.* FROM app.orders o WHERE o.id = ANY($1::bigint[]);
SELECT u.id, l.* FROM app.users u
CROSS JOIN LATERAL (SELECT * FROM app.orders o WHERE o.user_id = u.id ORDER BY o.created_at DESC LIMIT 3) l
WHERE u.id = ANY($1::bigint[]);
```
Prove: new plan, same result set (compare counts and a checksum over a sample: `references/view-and-analytics-patterns.md`, section 9), lower buffers.
Stop: when the rewrite changes semantics (NULL handling, duplicates, ordering ties) and the owner has not ratified it: report it as a CONTRACT CHANGE, not a fix.

## Playbook F: planning time dominates, or joins of many tables misbehave

Symptom: `Planning Time` of tens of milliseconds, or a plan that changes with the number of joined tables.
Evidence: `EXPLAIN (ANALYZE, SUMMARY)`: planning versus execution; count of relations and partitions; `SHOW join_collapse_limit; SHOW from_collapse_limit; SHOW geqo_threshold;`.
Read: above `join_collapse_limit` (default 8, observed on PostgreSQL 18.7, 2026-12-08) relations the planner keeps the written join order for the excess and may pick a poor one; above `geqo_threshold` (default 12, observed on PostgreSQL 18.7, 2026-12-08) it
switches to a randomised search. Partitioned tables multiply the relations planned unless pruned at plan time.
Fixes ranked: cut tables out of the query (drop unused joins; PG 18 removes a redundant self-join on a unique key; observed on PostgreSQL 18.7, 2026-12-08: a join of `users` to itself on its primary key planned as one `Seq Scan`); pre-aggregate subresults into subqueries or a materialised view;
`SET LOCAL join_collapse_limit = 12;` for a known statement (cost: planning time grows steeply); fix pruning (`partitioning.md`); a prepared statement or generic plan amortises planning.
Prove: `Planning Time` and plan shape before and after; the setting scoped with `SET LOCAL` inside the statement's transaction.
Stop: a query joining twenty tables is a model problem, not a planner one: hand to a view or reporting table design.

## Playbook G: memory spills and parallelism

Symptom: `Sort Method: external merge  Disk:`, `Hash Batches` above 1, `temp_blks_written`, or `Workers Launched` below `Workers Planned`.
Evidence: the plan lines above; `SHOW work_mem; SHOW hash_mem_multiplier; SHOW max_parallel_workers_per_gather;`.
Read: one query can use `work_mem` several times (every sort and hash node, times each parallel worker), times the connections: the maximum is a product, not the setting.
Fixes ranked: reduce the data before the sort or hash (filter earlier, project fewer columns); an index that supplies the order; then `SET LOCAL work_mem = '64MB';` for the statement,
after computing worst-case memory (`work_mem` x nodes x workers x concurrent sessions) against RAM; `hash_mem_multiplier` gives hash nodes extra headroom over sorts.
Fewer workers than planned means the pool (`max_parallel_workers`) was busy: not a plan bug, a capacity signal.
Prove: `Disk:` gone, `Batches: 1`, temp blocks 0 in the plan, and the server's total memory use under the statement's concurrency stays under budget.
Stop: raising the global `work_mem` to cure one report is a capacity change (hand to the owner/architect), not a query fix.
