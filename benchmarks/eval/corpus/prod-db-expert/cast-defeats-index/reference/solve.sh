#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: query shape. The predicate applies a cast to the column, created_at::date, so the btree index on created_at cannot serve it. The plan shows a Seq Scan with
Filter: ((created_at)::date = '2026-01-05'::date) and Rows Removed by Filter: 4948790 to return 51210 rows, reading 151211 blocks.

Fix (cheapest, no schema change): rewrite the predicate as a half-open range on the raw column:
  SELECT id, total FROM app.orders
  WHERE created_at >= TIMESTAMPTZ '2026-01-05' AND created_at < TIMESTAMPTZ '2026-01-06';
Mind the time zone: the day boundary is in the session time zone, so pass the boundaries with the zone the dashboard means.
Alternative when the query text cannot change: CREATE INDEX CONCURRENTLY orders_created_date ON app.orders (((created_at AT TIME ZONE 'UTC')::date)) and query that exact expression; this costs write amplification and space.
Proof: re-run EXPLAIN (ANALYZE, BUFFERS) with the same date; expect an Index Scan or Bitmap Heap Scan on orders_created_at_idx, buffers in the hundreds, not 150000; median of 5 runs against the baseline spread; check the row count equals 51210.
Rollback: restore the old predicate; DROP INDEX CONCURRENTLY for the alternative.
Not measured: the dashboard's other queries and production concurrency.
ANS
