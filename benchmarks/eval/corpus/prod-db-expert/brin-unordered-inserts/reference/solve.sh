#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: a BRIN index only works when the heap is physically ordered by the column, and here it is not. stats.txt: pg_stats correlation of created_at = 0.0211 (near zero), because 12 loaders replay different days at once so every 128-page range holds many days. Every range's min..max therefore overlaps the 10-minute predicate: the Bitmap Index Scan returns 638,720,000 candidate rows, the heap scan is lossy over 4,990,000 blocks and Rows Removed by Index Recheck: 612,400,000, for 18,900 real rows (41.8 s, 4.99 million reads).
Fix, safe on a live write-heavy table: a btree, which does not depend on physical order:
  CREATE INDEX CONCURRENTLY events_created_at_btree ON ingest.events (created_at);
The BRIN index (1.4 MB) can stay for now and be dropped afterwards with DROP INDEX CONCURRENTLY once the planner no longer picks it. Do not use CLUSTER or VACUUM FULL to restore physical order: it takes an ACCESS EXCLUSIVE lock on 40 GB of a table written around the clock; shrinking pages_per_range will not help with a correlation of 0.02.
Proof: re-run EXPLAIN (ANALYZE, BUFFERS) of query.sql: expect an Index Scan or Bitmap Index Scan on the btree with Rows Removed by Index Recheck near zero and buffers in the thousands, not millions; compare execution time.
Cost and rollback: the build scans the table once (long, no blocking writes, needs extra disk of the order of 20 GB and adds write cost per insert); roll back with DROP INDEX CONCURRENTLY events_created_at_btree. If a CONCURRENTLY build fails it leaves an INVALID index that must be dropped.
Not measured: build time on the real table.
ANS
