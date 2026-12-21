#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: the filter column is not in the table's sorting key, so the sparse primary index cannot skip anything. schema.txt: ORDER BY (tenant_id, event_time); the query filters only on user_id. plan.txt: PrimaryKey Condition: true, Granules: 61200/61200, so every granule is read (501,283,120 rows, 9.81 s) to return 412 rows. MinMax and Partition are also Condition: true, since nothing in the WHERE touches tenant_id or event_time.
Fix: keep a second physical order for this access path, a projection sorted by the filter column (the table is live, so no table rewrite):
  ALTER TABLE telemetry.events ADD PROJECTION p_by_user (SELECT * ORDER BY user_id, event_time);
  ALTER TABLE telemetry.events MATERIALIZE PROJECTION p_by_user;
New inserts are written in both orders from then on; MATERIALIZE rewrites the existing parts in the background as a mutation.
Proof: re-run EXPLAIN indexes = 1 on query.sql after the mutation finishes (system.mutations): expect the projection to be chosen and Granules in the single or low double digits instead of 61200/61200; compare read_rows and query_duration_ms in system.query_log against 501,283,120 rows and 9.81 s.
Cost and rollback: the projection stores a second copy of the table (about another 38 GiB compressed) and makes every insert write twice; the MATERIALIZE mutation competes with merges for IO, so run it off-peak. Roll back with ALTER TABLE telemetry.events DROP PROJECTION p_by_user. Nothing else would help: more threads, OPTIMIZE or a smaller index_granularity do not make the primary index prune on a column it does not contain.
Not measured: the mutation time on the real table.
ANS
