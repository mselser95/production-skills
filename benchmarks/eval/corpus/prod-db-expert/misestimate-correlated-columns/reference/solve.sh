#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: a misestimate from predicates the planner treats as independent. In plan.txt the Parallel Seq Scan on addresses is estimated rows=1 but returns rows=100 per loop with loops=2 (200 in all;
stats.txt confirms 200 rows match), and stats.txt shows no extended statistics objects. city and zip are tracked separately (100 and 1000 distinct values), and the planner multiplies their selectivities
as if independent: 1/100 * 1/1000 of 200000 rows is about 2. But zip determines city (1000 distinct pairs for 1000 zips: a functional dependency), so the real selectivity is that of zip alone, about 200 rows.

Fix (cheapest, reversible, no index and no memory change):
  CREATE STATISTICS fx.addr_city_zip (dependencies) ON city, zip FROM fx.addresses;
  ANALYZE fx.addresses;
Use the dependencies kind. Observed on a rebuild of this very data: the same statistics object created with (dependencies, ndistinct, mcv) did NOT improve the estimate for this value (it stayed at about 2), because the
mcv list cannot hold 1000 pairs and takes precedence for a pair outside it; dependencies alone gave an estimate of about 199.
Proof: re-run the same EXPLAIN (ANALYZE, BUFFERS) with the same values and compare the estimate to the actual rows; on the rebuilt data the scan estimate went from rows=1 to rows=117 per worker (about 200 in all, actual 100 per loop).
On this small data the plan SHAPE did not change (the nested loop is still right for 200 rows), so expect an accurate estimate, not a faster query here; the gain appears where the wrong estimate used to pick a bad join strategy.
Cost: slightly longer ANALYZE and planning, a little catalog space. Rollback: DROP STATISTICS fx.addr_city_zip; ANALYZE fx.addresses;
Not measured: production data volume, other queries on addresses (check pg_stat_statements for regressions), and values not covered by the dependency.
ANS
