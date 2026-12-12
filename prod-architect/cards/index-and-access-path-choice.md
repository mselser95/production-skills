---
id: index-and-access-path-choice
cite: paper:access-path-selection-relational
evidence: strong
thresholds: derived
decision: which indexes to create on a relational table, and how to confirm the planner will use them
tools: db-postgres
related: query-planner-trust-and-limits, btree-vs-lsm, btree-key-width-and-height, data-model-choice, declarative-queries-and-optimizer-search, graph-and-relationship-queries, online-schema-change, optimizer-search-and-extensibility, search-index-vs-database, sharded-secondary-indexes-and-routing, text-index-build-and-postings-compression, unique-id-generation, vector-similarity-index-choice
---
## When
Preconditions: A query is slow or a new access pattern ships; you can run EXPLAIN (ANALYZE, BUFFERS) on production-like data, and you know the write rate of the table. [own: an index decision needs both the read plan and the write cost]
Scale: Indexes pay off when a predicate keeps a small fraction of the table; at 10 percent of rows or more a sequential scan is often cheaper. [own: planning heuristic, depends on row width and cache state]
## Choose
- Let the cost-based planner pick between an index probe and a full scan from table statistics; your job is to offer a useful path, not to force one. [cite: paper:access-path-selection-relational] [tools: db-postgres]
- Index the column whose predicate is selective: few matching rows relative to the table. A low-selectivity column (a status flag) alone rarely helps. [cite: paper:access-path-selection-relational] [tools: db-postgres]
- Order composite index columns with equality predicates first, then the range or sort column, so one index serves the filter and the ORDER BY. [own: the standard B-tree prefix rule] [tools: db-postgres]
- Use a partial index when queries touch a small, stable subset (unprocessed rows, active tenants); it stays small and cheap to write. [own: index only the rows the query reads] [tools: db-postgres]
- Add INCLUDE columns for a covering index only when EXPLAIN shows heap fetches dominating an otherwise good index scan. [own: covering widens the index, so earn it with a measured heap cost] [tools: db-postgres]
- Read the plan before and after: compare estimated rows with actual rows and look at buffer counts, then decide. [cite: paper:good-query-optimizers-really] [tools: db-postgres]
- Index foreign-key columns used in joins, and those whose parent rows are deleted or updated: Postgres does not index them itself, and each parent delete or update scans the child table. Re-check plans afterwards. [own: Postgres behaviour; the cited paper found foreign-key indexes make estimation errors cost more] [cite: paper:good-query-optimizers-really] [tools: db-postgres]
```sql
CREATE INDEX CONCURRENTLY orders_tenant_created
  ON orders (tenant_id, created_at DESC) INCLUDE (total);
CREATE INDEX CONCURRENTLY orders_open ON orders (id) WHERE status = 'open';
EXPLAIN (ANALYZE, BUFFERS)
SELECT total FROM orders WHERE tenant_id = 42 ORDER BY created_at DESC LIMIT 20;
```
- Prefer one ordered balanced-tree index per access path over separate structures for equality, range and ordered reads: it serves all three at a cost that grows with the logarithm of the row count and keeps its shape under inserts and deletes; a hash index pays off only for pure equality lookups that never need order. [cite: paper:btree-large-ordered-indices]
## Avoid
- Adding an index per slow query without reading its plan; the planner may not choose it. [own: an unused index is pure write cost]
- Indexing every column "just in case": each index is paid on every insert, update of its columns and vacuum pass. [own: write cost per index is general practice]
- A composite index whose leading column is in no predicate when you need a bounded probe; a full index scan still works and newer Postgres versions can skip-scan, but neither is a cheap probe. [own: B-tree order is a prefix structure]
- Creating a large index without CONCURRENTLY on a live table (a plain build blocks writes), or running CONCURRENTLY inside a transaction block, which Postgres refuses: the migration must be non-transactional. [own: documented Postgres restriction on concurrent builds] [tools: db-postgres]
## Trade-offs
Every index speeds some reads and taxes every write, grows memory pressure and slows vacuum. Covering and partial indexes trade width or coverage for fewer heap visits. A plan that is fast today can flip when the data distribution shifts.
Reverse when the plan shows the index unused, or write cost on the table exceeds the read saving; drop it concurrently. [own: removal is the inverse decision]

Reversal trigger: Drop an index when it serves under 1% of reads over 30 days and costs write latency; add one when a query scanning over 10000 rows runs more than once per minute. [own: assumed each index adds at least one page write per row change, which 1 percent of reads cannot repay; index usage counters against a write-heavy load test give the real ratio]

## Failure modes
- Index never used. Detect with idx_scan equal to zero in pg_stat_user_indexes over a full business cycle.
- Planner ignores a good index because estimates are off. Detect with a large gap between estimated and actual rows in EXPLAIN ANALYZE.
- Write latency creeps up after index additions. Detect with insert and update p99 per table and total index size against table size.
- A failed concurrent build leaves an INVALID index that still costs writes. Detect with indisvalid false in pg_index; drop it and rebuild.
- Index bloat after heavy updates. Detect with index size growth against live rows; rebuild with REINDEX CONCURRENTLY.
## Alternatives
- Rewrite the query or add a materialized summary: wins when no index makes the predicate selective, built with db-postgres.
- Document-store compound indexes, built with db-mongo: wins when the data is document-shaped and already there.
- Cache the result, built with cache-redis: wins when the same read repeats and staleness is tolerable.
