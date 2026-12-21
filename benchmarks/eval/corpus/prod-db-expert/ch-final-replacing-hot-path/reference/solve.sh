#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: FINAL deduplicates at query time. plan.txt: the pipeline has ReplacingSortedTransform over MergingSortedTransform 36 -> 1, so the 6,214,880 rows of the account are merge-sorted and collapsed by the query itself, in a narrow stage, because 480 active parts have not been merged yet (elapsed 5.82 s against 0.31 s without FINAL for the same read_rows). Every dashboard refresh pays that cost, since the updates keep arriving all day.
Fix: do the deduplication as an aggregation, which parallelizes, and keep the same result:
  SELECT order_id, argMax(status, version) AS status, argMax(total, version) AS total
  FROM shop.orders
  WHERE account_id = 4417
  GROUP BY order_id
  HAVING status = 'open';
The filter on status must stay AFTER the argMax (HAVING), never before it, or a superseded 'open' row would come back. A second option is SETTINGS do_not_merge_across_partitions_select_final = 1, valid here because created_at never changes, so an order never spans partitions; it only helps when the range covers many partitions.
Proof: re-run both versions on the same account and compare: the result sets must be identical (SELECT ... EXCEPT in both directions returns zero rows), and system.query_log read_rows and query_duration_ms should show the new query well under the 5.82 s of FINAL.
Cost and rollback: no DDL; the new query is a code change, rolled back by restoring FINAL. The argMax query still reads all 6.2M rows, so it is bounded by the scan, not by the merge. Do not OPTIMIZE TABLE ... FINAL on a hot table to make FINAL cheaper, and do not raise max_final_threads: neither stops the dedup from running on every query.
Not measured: the timing of the rewritten query on the real table.
ANS
