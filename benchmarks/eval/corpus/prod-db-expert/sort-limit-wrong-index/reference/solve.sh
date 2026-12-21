#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Diagnosis: the table has the wrong index for this query, not a missing statistic. The planner walks messages_created_at_idx backwards to satisfy ORDER BY ... LIMIT 20 without a sort,
and checks tenant_id as a Filter on every row it visits: the plan shows Rows Removed by Filter: 187404412 before 20 rows were found, with Buffers: shared hit=211904 read=1322871.
Tenant 8123 has only 310 rows among 240 million, so the scan must walk almost the whole table to find 20 of them. messages_tenant_idx finds the 310 rows but cannot give them in created_at order.

Fix: a composite index with the equality column first, the ordering column second, so the 20 newest rows of one tenant are the first 20 entries of one index range:
  CREATE INDEX CONCURRENTLY messages_tenant_created_idx ON app.messages (tenant_id, created_at DESC);
CONCURRENTLY does not block the 900 writes per second; it cannot run inside a transaction block, takes a longer build and extra disk (several GB), and a failed build leaves an INVALID index that must be dropped. A leading created_at column would keep the same wrong shape.
After it is valid and verified, messages_tenant_idx becomes redundant (a prefix of the new index) and can be dropped later to save write cost; keep it until the proof is done.
Proof: re-run EXPLAIN (ANALYZE, BUFFERS) for tenant 8123 after the index is valid and compare with the baseline: expect an Index Scan using messages_tenant_created_idx, no Filter line, buffers in the tens instead of 1.5 million, and a time near the 0.9 ms the large tenant gets; also run it for the largest tenant to confirm no regression.
Rollback: DROP INDEX CONCURRENTLY app.messages_tenant_created_idx; nothing else changed.
Not measured: the build duration and the exact index size here.
ANS
