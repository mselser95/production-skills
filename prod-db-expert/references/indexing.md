<!-- sql-parse -->
# Index design rules (PostgreSQL)

Decision basis: the card `index-and-access-path-choice`. This file is the mechanics. An index is a trade: reads get faster,
every insert, delete and most updates get slower, and it takes disk and cache. Design it from the query's plan and the table's
write rate, never from the query text alone.

## Column order in a multicolumn B-tree

1. Equality columns first (`col = const`), the most selective first only when they are all always present; otherwise order by
   how many queries use the prefix.
2. Then ONE range column (`>`, `<`, `BETWEEN`). Columns after a range column cannot narrow the scan; they only filter inside the index.
3. Then the sort columns, when the query has `ORDER BY ... LIMIT`: an index matching the equality prefix then the order removes the sort and lets LIMIT stop early. Direction matters only when the sort mixes ASC and DESC: `(a ASC, b DESC)`.
4. PostgreSQL 18 skip scan lets a multicolumn B-tree serve a query with no restriction on its leading column(s), best when those columns have few distinct values (see `Index Searches` in the plan); it is not a cheap probe, so still lead with the columns every query filters on. Several single-column indexes can be combined with bitmap AND/OR, but a single multicolumn index serving the common predicate is usually faster and smaller. Use separate indexes when the predicates vary and no one prefix dominates.

## Variants

Covering (`INCLUDE`), partial and expression indexes: when to use each is in the card `index-and-access-path-choice`. Details the card lacks:
a partial index serves a query only if the planner can prove the query's predicate implies the index predicate (parameterised predicates may not match);
an expression index needs the identical expression in the query; a unique index on `lower(email)` enforces case-insensitive uniqueness; a constraint is the tool for integrity, so do not add a second index on the same columns.

## Which access method

- B-tree: equality, range, ordering, prefix `LIKE 'abc%'` (needs the right operator class in a non-C collation: `text_pattern_ops`). Default choice.
- GIN: contains-style queries: `jsonb` (`@>`, `?`), arrays (`@>`, `&&`), full text (`tsvector`), trigram search (needs the `pg_trgm` extension, not in the module bootstrap: a gap to report). Slower to update; fast-update pending lists matter on write-heavy tables.
- GiST: ranges, geometric data, exclusion constraints, nearest-neighbour. Overlap and distance operators.
- BRIN: very large, append-mostly tables whose column correlates with physical order (time, serial). Tiny; useless when `pg_stats.correlation` is far from 1 or -1.
- Hash: equality only; rarely better than B-tree; skip unless measured.
- Prefix and substring text search at scale: see card `search-index-vs-database`.

## Foreign keys and joins

Index referencing columns of growing child tables (reasoning in the card); prefer making it the leading column of an existing index.

## Finding unused and duplicate indexes

Unused (counters reset with the statistics; require weeks of production traffic covering month-end jobs; never decide on a fresh
or just-reset database):
```sql
SELECT s.schemaname, s.relname, s.indexrelname, s.idx_scan, pg_size_pretty(pg_relation_size(s.indexrelid)) AS size
FROM pg_stat_user_indexes s JOIN pg_index i ON i.indexrelid = s.indexrelid
WHERE s.idx_scan = 0 AND NOT i.indisunique AND NOT i.indisprimary
ORDER BY pg_relation_size(s.indexrelid) DESC;
```
Duplicates: same table, same ordered column list, same predicate:
```sql
SELECT indrelid::regclass AS tbl, array_agg(indexrelid::regclass) AS dupes
FROM pg_index GROUP BY indrelid, indkey, indclass, indpred::text, indexprs::text HAVING count(*) > 1;
```
An index that duplicates the prefix of a longer index is also redundant unless it is unique or serves a different sort.
Also check replicas: an index unused on the primary may serve a read replica.

## Cost and size

Rule of thumb: each extra index adds roughly one more page write path per insert; on a table with 10 indexes an insert touches 11 structures.
Updates that change an indexed column cannot be HOT (see `locks-vacuum-bloat.md`). Size: `SELECT pg_size_pretty(pg_relation_size('idx_name'));`.
Report the count of indexes on the table and the table's write rate in the finding.

## Building and dropping online

- `CREATE INDEX CONCURRENTLY name ON t (...)`: two table scans, does not block writes, cannot be inside a transaction, takes longer. If it fails or is cancelled it leaves an invalid index: `SELECT indexrelid::regclass FROM pg_index WHERE NOT indisvalid;` then `DROP INDEX CONCURRENTLY` and retry.
- Progress: `SELECT * FROM pg_stat_progress_create_index;`
- Unique index to back a constraint online: build concurrently, then `ALTER TABLE t ADD CONSTRAINT c UNIQUE USING INDEX idx;`.
- `REINDEX INDEX CONCURRENTLY idx` rebuilds a bloated index without blocking.
- `DROP INDEX CONCURRENTLY` removes without blocking; for a safe retire, first confirm zero scans over a full business cycle, keep the DDL to recreate it, then drop.
- Under the module the migration role has `lock_timeout = 5s` and `statement_timeout = 10min`: a long concurrent build can hit the 10 minute limit; raise it for that session only (`SET statement_timeout = '30min'`), with the owner's agreement, and say so.
- Process and rollout: card `online-schema-change`.

## Verify the planner uses it

After creation run `ANALYZE t;` then the same EXPLAIN. If the plan ignores the index, check in order: predicate shape (sargability), column
order, data type or collation mismatch, statistics, then cost settings (`random_page_cost` on SSD). Do not force with `enable_*` outside a
diagnostic session.
