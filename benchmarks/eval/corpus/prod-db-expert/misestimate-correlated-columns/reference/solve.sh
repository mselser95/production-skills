#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: a misestimate from correlated predicates. In plan.txt the Seq Scan on addresses is estimated rows=1 but returns rows=48000 (actual), and stats.txt shows no extended statistics:
the planner multiplies the separate frequencies of city (0.004) and zip (0.0001) as if independent, but a zip belongs to exactly one city, so the real selectivity is the zip's alone.
The 48000x underestimate makes it choose a nested loop with index probes for the joins (loops=48000 then 1890000 rows), which is where the 9 s and 8M buffer hits go.

Fix (cheapest, reversible, no index and no memory change):
  CREATE STATISTICS addr_city_zip (dependencies, ndistinct, mcv) ON city, zip FROM app.addresses;
  ANALYZE app.addresses;
Proof: re-run EXPLAIN (ANALYZE, BUFFERS) with the same values; the estimate on the addresses scan should be within a few times of 48000, the join should switch to hash joins, and buffers should drop; run it 5 times and compare to the baseline spread.
Cost: slightly longer ANALYZE and planning, a little catalog space. Rollback: DROP STATISTICS app.addr_city_zip; ANALYZE app.addresses;
Not measured: production data volume and other queries on addresses; confirm in pg_stat_statements that no neighbour regressed.
ANS
