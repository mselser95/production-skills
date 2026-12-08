#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: query shape. The predicate applies a cast to the column, created_at::date, so the btree index on created_at cannot serve it. plan.txt shows a Parallel Seq Scan with
Filter: ((created_at)::date = '2026-01-05'::date) and Rows Removed by Filter: 199280 per worker, returning 1440 rows in all, with Buffers: shared hit=2942.

Fix (cheapest, no schema change): rewrite the predicate as a half-open range on the raw column:
  SELECT id, total FROM fx.orders2
  WHERE created_at >= TIMESTAMPTZ '2026-01-05 00:00+00' AND created_at < TIMESTAMPTZ '2026-01-06 00:00+00';
Mind the time zone: a date boundary for a timestamptz is a zone choice, so state the zone the dashboard means (the session TimeZone is UTC here).
Alternative when the query text cannot change: an expression index. A plain index on (created_at::date) or on date(created_at) is REFUSED for a timestamptz column (the cast depends on the session time zone, so it is not
IMMUTABLE: "functions in index expression must be marked IMMUTABLE"). The form that builds fixes the zone inside the expression, and the query must then use that exact expression:
  CREATE INDEX CONCURRENTLY orders2_created_utc_date ON fx.orders2 (((created_at AT TIME ZONE 'UTC')::date));
  ... WHERE (created_at AT TIME ZONE 'UTC')::date = DATE '2026-01-05'
This costs write amplification and space; the range rewrite needs neither.
Proof: re-run EXPLAIN (ANALYZE, BUFFERS) with the same date; expect an Index Scan on orders2_created_at_idx with buffers in the tens (observed on a rebuild: shared hit=11 read=7 against 2942), the same 1440 rows; median of 5 runs against the baseline spread.
Rollback: restore the old predicate; DROP INDEX CONCURRENTLY for the alternative.
Not measured: the dashboard's other queries and production concurrency.
ANS
