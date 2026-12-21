#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: the existing partial index cannot be used because its predicate is not implied by the query's WHERE clause. orders_open_idx is built WHERE status = 'open'; the query asks for status <> 'closed', which also covers pending and shipped rows that are not in that index, so the planner cannot prove the index holds every matching row and falls back to a Parallel Seq Scan (Rows Removed by Filter: 39,999,938, 8813 ms). Do not add AND status = 'open' to the query: it would use the index (0.4 ms) but returns 9 rows instead of 185, a wrong answer, not a fix.
Fix: an index whose predicate the query implies (the same condition as written), built without blocking writes:
  CREATE INDEX CONCURRENTLY orders_customer_not_closed_idx ON shop.orders (customer_id) WHERE status <> 'closed';
A plain CREATE INDEX CONCURRENTLY ... ON shop.orders (customer_id) also works but also indexes the 55 percent of closed rows. Keep orders_open_idx if other statements use it.
Proof: re-run EXPLAIN (ANALYZE, BUFFERS) of query.sql: expect an Index Scan or Bitmap Heap Scan on the new index, 185 rows, buffers in the hundreds; compare execution time, and confirm the 185 rows are unchanged.
Cost and rollback: one concurrent build over 120 million rows (long, extra disk, extra write cost for the 45 percent non-closed rows); roll back with DROP INDEX CONCURRENTLY orders_customer_not_closed_idx; a failed build leaves an INVALID index to drop.
Not measured: build time on the real table.
ANS
