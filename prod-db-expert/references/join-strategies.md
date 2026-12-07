# Join strategies and join order (PostgreSQL 14 to 18)

Cards: `query-planner-trust-and-limits`. Companions: `plan-reading.md` (node anatomy), `statistics-and-planner.md` (why estimates are wrong), `query-rewrites.md` (shape), `indexing.md` (inner-side index).
A join problem is almost always an estimate problem: the planner picked the best plan for the row counts it believed. Prove the belief was wrong from the plan before touching anything. Behaviour needing a given version says so.

## The three strategies

| Strategy | Cost driver | Wins when | Loses when |
|---|---|---|---|
| Nested Loop | outer rows x cost of one inner probe | outer is small (tens to low thousands) AND the inner has an index on the join column (`Index Scan ... Index Cond: (b.a_id = a.id)`); also the only strategy for non-equality joins and LATERAL | outer is large or underestimated: `loops` in the millions; inner is a seq scan (no index) |
| Hash Join | build the smaller side into memory once, probe with the other: roughly linear in both inputs | equality join, medium to large inputs, no useful order or index; the build side fits in `work_mem x hash_mem_multiplier` | build side underestimated, then batches to disk (`Batches` above 1); very large build sides with a selective probe |
| Merge Join | both inputs sorted on the join key (explicit `Sort` or index order), then one pass | both sides large and already ordered (index scans in key order), or the result is needed in that order anyway; FULL joins on sortable keys | needs sorts that spill; one side is highly selective (nested loop would touch fewer rows) |
Hash and merge need an equality condition; a join on `<`, `BETWEEN` or `ILIKE` is a nested loop (or a rewrite, `query-rewrites.md`). FULL OUTER JOIN needs hash or merge.
Variants worth recognising: Memoize (PG 14+) caches inner results per outer key under a nested loop (`Hits`, `Misses`, `Evictions`; many evictions means the cache is too small or keys too spread; it is a planner choice, `enable_memoize`); Parallel Hash (PG 11+) builds one shared hash table across workers (`Parallel Hash` node; a `Gather` above it); Hash Semi and Anti joins for `EXISTS`/`NOT EXISTS`.

## How a wrong estimate picks the wrong strategy, and the proof

1. `EXPLAIN (ANALYZE, BUFFERS)`; for each join node compare estimated `rows` to actual `rows` for BOTH inputs, remembering that in a node under a nested loop, actual rows and time are PER LOOP: multiply by `loops`.
2. The first (deepest) node off by 10x or more is the cause; everything above inherits it.
3. Typical signatures:
   - Nested loop chosen on an underestimate: outer `rows=3` estimated, `rows=250000` actual; inner `loops=250000`; the inner's per-loop time x loops is the missing time. Proof: the inner node's `actual time` x `loops` accounts for most of the total.
   - Hash join with spill from an underestimated build side: `Hash` node `Batches: 16 Memory Usage: 4096kB` (text EXPLAIN prints `Batches: N (originally M)` when it grew; `Original Batches` is the JSON key) with an estimated row count far below actual; or a `Batches` line showing growth during execution. Plus `temp read/written` in `Buffers`.
   - Merge join with an expensive `Sort` below it: `Sort Method: external merge Disk: ...kB` on a side that was estimated small.
   - Hash join chosen where a nested loop on a selective outer would be orders of magnitude cheaper: probe side has `Rows Removed by Join Filter` or the whole inner table is scanned to find a handful of matches; estimated outer rows far above actual.
   - Parallel plan with `Workers Launched` below `Workers Planned`: the plan was costed for more workers than ran (`max_parallel_workers` contention).
4. Reproduce the flip: change one thing at a time in a diagnostic session (`SET LOCAL enable_nestloop = off` or `enable_hashjoin = off` inside `BEGIN; ... ROLLBACK;`) and show the alternative plan is faster in actual time. That proves the cost model chose wrongly; it does not make the setting the fix (ladder below).

## Join order, collapse limits, GEQO

- The planner searches join orders exhaustively up to a limit: `join_collapse_limit` and `from_collapse_limit` (both default 8) bound how many relations are reordered; beyond that, the explicit `JOIN` order in the SQL is partly kept. Above `geqo_threshold` (default 12) relations the genetic optimizer takes over and plans are randomised but deterministic for a fixed `geqo_seed`, so they change when costs or statistics move, not run to run (`geqo` on by default). Verify values with `SHOW`.
- Symptoms: `Planning Time` of tens or hundreds of ms on a join of many tables; a plan that differs between sessions with identical statistics; a good plan appearing only after reordering the `FROM` list.
- Evidence and levers: `EXPLAIN (ANALYZE)` shows `Planning Time`; compare with `SET LOCAL join_collapse_limit = 1` (take the order as written) to see whether a different order is better, and with a higher limit to see planning time grow. A permanent fix is a query shaped with the selective relations joined first via a subquery or CTE as an explicit boundary (PG 12+ inlines a CTE only when it is referenced once and has no side effects; `MATERIALIZED`/`NOT MATERIALIZED` override that, and `MATERIALIZED` is an optimisation fence with the cost of materialising it), or views that stay small. A raised limit costs planning time on EVERY execution: scope to the transaction and measure.
- Many-way joins with `OR` or outer joins reduce the planner's freedom (outer joins cannot always be reordered): note which joins are LEFT and whether they can be INNER.

## Semi joins, anti joins, LATERAL, elimination

- `EXISTS (SELECT 1 FROM b WHERE b.a_id = a.id)` and `a.id IN (SELECT a_id FROM b)` become a semi join (`Hash Semi Join`, `Nested Loop Semi Join`): stop at the first match, no duplicate rows. They are usually equivalent in plan; `JOIN` + `DISTINCT` is not (duplicates, extra sort/hash).
- `NOT EXISTS (...)` becomes an anti join (`Hash Anti Join`): the safe form for "rows with no match".
- `NOT IN (SELECT col ...)` has different semantics when the subquery returns a NULL: the whole predicate is never true, so it returns no rows; and the planner cannot make it an anti join. It runs as a SubPlan (hashed if it fits in `work_mem x hash_mem_multiplier`, otherwise a rescan per row: `SubPlan` with `loops` equal to the outer rows). Evidence: a `SubPlan` node in the plan (the EXPLAIN text for the hashed form differs by version, changed in PG 17: read the version's output). Semantics and rewrites are owned by `query-rewrites.md`. Fix: `NOT EXISTS`, after confirming the NULL semantics the caller wants (state the behaviour change if the column can be NULL).
- `LEFT JOIN LATERAL (SELECT ... ORDER BY ... LIMIT 1) ON true` is the top-N-per-group shape: nested loop with an index on the inner `(key, order_col)`; fast when outer is small, a full re-run per outer row otherwise. Compare with `row_number()` over a sort (`analytics.md`) for large outers. Evidence: inner `loops` times per-loop time.
- Join elimination: a `LEFT JOIN` to a table on its unique key, with none of its columns used, is removed by the planner; the join must provably add no rows. It needs a unique index on the join column(s) of the inner side (no unique index, no removal). Recent releases may remove more cases (PG 18's release notes mention self-join removal: verify before relying on it).
- Redundant joins from ORM-generated views: look for tables in the plan whose columns never reach the output.

## Memory: work_mem and hash_mem_multiplier

- A hash table may use `work_mem x hash_mem_multiplier`; sorts use `work_mem`. `work_mem` default 4MB. `hash_mem_multiplier` default is 1.0 up to PG 14 and 2.0 from PG 15 (verify with `SHOW`). Each Sort/Hash node of each query (and each parallel worker) can take its own allowance: memory = nodes x workers x connections, so global increases are dangerous; the quantity is per node, not per query.
- Evidence of need: `Batches` above 1 on a Hash, `Sort Method: external merge`, `temp_blks_written` in `pg_stat_statements`, temp-file lines in the log (the module logs temp files over 10 MB).
- Worked example: the hash build side is estimated at 2M rows x 60 bytes = about 120 MB actual (plus per-tuple overhead; treat 1.3x as a rough lower bound and read the real `Memory Usage` from the plan). With `work_mem = 4MB` and multiplier 2.0 the limit is 8 MB: about 16 batches (a power of two), so the probe side is also written and re-read in 20 pieces. `SET LOCAL work_mem = '96MB'` with multiplier 2.0 gives 192 MB: one batch. The cost: 192 MB for THIS node; twenty concurrent such queries (a full pool of 20) is about 4 GB. Compute before applying; raise `hash_mem_multiplier` instead of `work_mem` when only hashes need it.
- Prove: re-run with the setting, `Batches: 1`, no temp `Buffers`, time before and after; run it under concurrency if the setting is to ship. Scope: `SET LOCAL` in the transaction, or per role for one reporting role; global change is the last resort and a capacity finding.
- Fixing the estimate is better than buying memory: if the build side is large only because the estimate led to the wrong side being built (a larger table hashed while the smaller is probed), the estimate is the bug.

## Correlated predicates

Two filters on one table that are correlated (`city` and `zip`, `status` and `type`) are multiplied as if independent, underestimating rows and tipping the join into a nested loop. Confirm: the scan node's estimate is the product of the single-column selectivities (`pg_stats` per column) while the actual is much larger. Fix: `CREATE STATISTICS` on those columns (`statistics-and-planner.md`; `dependencies`, `ndistinct`, `mcv` kinds, PG 12+ for mcv; PG 14+ also supports statistics on expressions), then `ANALYZE` and re-plan. Extended statistics apply to clauses on ONE table; they do not repair an error in the join clause's selectivity across tables. For that: check `n_distinct` on the join columns, raise the statistics target on them, or reshape the query (pre-aggregate one side so the join sees the real row counts).

## Fix ladder for a join plan, with the proof for each rung

1. Statistics: `ANALYZE` the tables (check `last_autoanalyze`, `n_mod_since_analyze`), a higher target on the join and filter columns, extended statistics. Proof: the first misestimated node's `rows` now within about 3x of actual, and the plan changed on its own.
2. Predicate or index shape: sargable predicates; an index on the inner join column (and the filter columns after it, `indexing.md`) so the nested loop probe is an index scan; a partial or covering index to remove heap fetches. Proof: the inner node becomes an `Index Scan` with `Index Cond` on the join key; `Buffers` per loop drop.
3. Rewrite: pre-aggregate before joining; `EXISTS` for `IN`/`NOT IN`; a `LATERAL` top-N; split a many-way join with an explicit subquery (a boundary the planner cannot reorder across); remove joins that add no columns. Proof: same result set (compare row counts and a checksum of key columns on both versions), plan shape and time better, parameters unchanged.
4. Settings scoped to the transaction: `SET LOCAL work_mem`/`hash_mem_multiplier` for a spill; `join_collapse_limit` for a many-table query; `random_page_cost` only with evidence about storage. Proof: before/after plan, memory computed for the concurrency.
5. Never a global planner toggle: `enable_nestloop = off` (or any `enable_*`) in `postgresql.conf` or for a role is a mask that breaks the next query for which a nested loop is right. The only valid use is a diagnostic session to show an alternative plan. If a rung 1-3 fix is impossible, report it as a finding with the toggle's blast radius.
Always check the table's other top queries after a change (`pg_stat_statements` `mean_exec_time` of the neighbours): a statistics or index change moves every plan on that table.

## Symptom, evidence, likely cause

| Symptom | Evidence in the plan | Likely cause |
|---|---|---|
| Slow only for large tenants or wide ranges | nested loop, inner `loops` huge | outer underestimated: stale or missing stats, correlated filters |
| Fast at first, slow after a data load | same plan shape, new row counts; old `last_autoanalyze` | statistics not refreshed after bulk change |
| Temp files, `Disk:` or `Batches` above 1 | Hash `Batches`, `temp written` | `work_mem x hash_mem_multiplier` below the real build side, or wrong side hashed |
| Seq scan inside a nested loop | inner `Seq Scan` with `loops` in the thousands | no index on the inner join column, or the type or collation differs from the outer's |
| Large `Rows Removed by Join Filter` | nested loop with a non-index join condition | a non-equality condition left in the join; move filters, add the condition to the index |
| Many seconds of `Planning Time` | planning time dominates; 10+ tables | collapse limits/GEQO, many partitions (`partitioning.md`), many indexes |
| Plan differs between runs of one query | generic vs custom plan (prepared), moving statistics, or GEQO after statistics change | `geqo_threshold` exceeded; see `statistics-and-planner.md` |
| NOT IN very slow | `SubPlan` with large `loops` | subquery does not fit in hashed-subplan memory, or NULL semantics prevent an anti join |
| Estimate right per node, join still off | join output rows off by 10x with both inputs right | join column correlation or skew: `n_distinct`, MCV on the join key; pre-aggregate |
| Sort feeding a Merge Join spills | `Sort Method: external merge` below `Merge Join` | missing index in key order, or memory below the sorted set |

Not validated by this file: parallel-query tuning (`max_parallel_workers_per_gather` and cost parameters), JIT effects on joins, cross-version differences beyond those named; check the release notes of the target version.
