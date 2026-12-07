# Reading a PostgreSQL plan

Run `EXPLAIN (ANALYZE, BUFFERS, SETTINGS)`. Read from the innermost, deepest-indented node outward; children run before parents.
Per node the numbers are: estimated `rows`, actual `rows`, `loops`, actual time (first row..all rows, in ms). Actual time and
actual rows are PER LOOP: multiply by `loops` for the node's total. A node's time includes its children: subtract them to get
the exclusive time, which is where the work happened.

## Scan nodes

- Seq Scan: reads the whole table. Fine for small tables or when most rows qualify; bad when `Rows Removed by Filter` dwarfs rows returned.
- Index Scan: walks the index and visits the heap per match. Bad when it returns a large fraction of the table (random heap I/O), or when `Rows Removed by Filter` is large (the index only covers part of the predicate: the rest is a filter).
- Index Only Scan: answers from the index. Check `Heap Fetches`: near the row count means the visibility map is stale (vacuum), so it is no better than an Index Scan.
- Bitmap Index Scan + Bitmap Heap Scan: collects matching pages, then reads them in physical order. Good for medium selectivity and for combining indexes (BitmapAnd, BitmapOr). `Heap Blocks: lossy` means work_mem was too small to keep exact row pointers: more rechecks.
- TID Scan, Function Scan, Values Scan, CTE Scan, Subquery Scan: rarely the problem; a CTE Scan on a large materialised CTE read many times is.

## Join nodes

- Nested Loop: inner side runs once per outer row. Good with a tiny outer and an indexed inner. Bad when the outer estimate was too small (a misestimate turned 10 rows into 100k loops).
- Hash Join: builds a hash on the smaller side. Look at `Buckets`, `Batches`, `Memory Usage`: `Batches` above 1 means it spilled to disk.
- Merge Join: needs both sides sorted; cheap when an index supplies the order, else it adds sorts.
- Semi and Anti joins (from EXISTS, NOT EXISTS, IN): normal and efficient; `Hash Anti Join` is the healthy form of NOT EXISTS.
- `Join Filter` with large `Rows Removed by Join Filter`: a non-equality condition applied after the join, no index can help it.

## Shape nodes

- Sort: `Sort Method: quicksort Memory: ...kB` is fine; `external merge Disk: ...kB` spilled. `top-N heapsort` means ORDER BY ... LIMIT without a usable index but bounded memory.
- Incremental Sort: part of the order came from an index; good.
- HashAggregate / GroupAggregate: Hash may report `Batches` and `Disk Usage` when it spilled. GroupAggregate needs sorted input.
- Limit: a Limit above a Sort over a big input means the full set was sorted to return few rows: an index on the sort key removes the sort.
- Materialize, Memoize: caching of the inner side. Memoize shows `Hits`/`Misses`/`Evictions`; many evictions means the cache is too small for the key spread.
- Append / Merge Append under partitioned tables: count the partitions scanned; many children with `(never executed)` is pruning at run time working; all children scanned means the predicate does not match the partition key.
- Gather / Gather Merge: parallel query. Compare `Workers Planned` and `Workers Launched`.
- WindowAgg, Unique, SetOp, CTE: window functions need input sorted by partition and order keys.
- ModifyTable, with triggers: `Trigger ... time=` lines at the bottom of an EXPLAIN ANALYZE of a write are often the real cost (foreign key checks, audit triggers).

## BUFFERS

In PostgreSQL 18 `BUFFERS` is included automatically with `ANALYZE`. `Buffers: shared hit=H read=R dirtied=D written=W` per node: pages from cache (hit), from the OS or disk (read), modified by this
node (dirtied), evicted dirty pages written by this backend (written). `temp read` and `temp written` are spill files. Pages are 8 kB:
read=12500 is about 100 MB. A node with a small time but huge `hit` count is cheap only because the cache is warm. With
`track_io_timing` on (the module does), `I/O Timings: shared read=...` shows how much of the time was waiting for disk.

## Other lines

- PostgreSQL 18 prints `Index Searches: N` on index scan nodes (a count of index descents: a large number on one node means many separate searches, e.g. `= ANY` lists or skip scans) and shows fractional actual row counts (`rows=99.00`, an average per loop): read them as averages.
- `Rows Removed by Filter: N`: rows read and thrown away at this node. Compare with actual rows: a ratio of 100 or more is the signal for a missing or mis-shaped index.
- `Planning Time` vs `Execution Time`; `Planning: Buffers:` shows catalog reads during planning.
- `JIT: Functions, Timing`: if generation, inlining and optimization times add up to a large share of execution time on an OLTP-sized query, JIT is the cost; test with `SET jit = off` for that query before concluding.
- `Settings:` lists non-default planner settings active for the run: a leftover `enable_seqscan = off` explains an impossible plan.
- `(never executed)`: the node was pruned or the outer side was empty.
- `actual ... rows=0 loops=N` at the inner side of a nested loop: the loop found nothing N times.

## Estimate error

The ratio is `max(est/actual, actual/est)` per node. Rule of thumb: above 10x at a node that DRIVES a join choice (an outer side,
a filter feeding a join, a group count feeding a hash size) is the finding; above 10x at a leaf that feeds nothing important is
noise. Errors compound upward, so fix the lowest one first, then re-read. Estimates under a `loops` node are per loop: compare
`rows * loops` with the actual total when reasoning about the join.

## Reading order checklist

1. First large misestimate. 2. Exclusive time by node. 3. Buffers read vs hit. 4. Spills. 5. loops times per-loop. 6. Rows removed.
7. Heap fetches. 8. Workers. 9. JIT. 10. Planning vs execution. If two nodes tie, fix the one lower in the tree.
