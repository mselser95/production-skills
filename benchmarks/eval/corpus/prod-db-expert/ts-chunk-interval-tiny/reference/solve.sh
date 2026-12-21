#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: the hypertable's chunk_time_interval is one minute (schema.txt: time_interval=00:01:00), so 60 days of data are 86402 chunks. Execution is fast (Execution Time: 2.104 ms, the ChunkAppend excludes 86387 chunks) but the planner has to open and prune tens of thousands of chunks on every statement: Planning Time: 3874.552 ms. Too many tiny chunks is the problem, not an index, memory or statistics.
Fix: make new chunks a sensible size (here about 3 million rows, ~1 GB per day, a day is right; a chunk should fit comfortably in memory with its indexes):
  SELECT set_chunk_time_interval('telemetry.readings', INTERVAL '1 day');
This only affects NEW chunks. The 86402 existing chunks keep their one-minute ranges and keep costing planning time until they age out under retention, or are merged (merge_chunks, TimescaleDB 2.18 and later) or recompressed into bigger ones in a maintenance window. The statement itself is a metadata change with no table rewrite.
Proof: re-run EXPLAIN (ANALYZE) of query.sql before and after, and compare Planning Time and num_chunks in timescaledb_information.hypertables; for the recent window Planning Time should fall from seconds to milliseconds once the 15-minute window sits in a day chunk (old chunks outside the window still count until merged, so test on a window that touches only new chunks).
Cost and rollback: no lock beyond a catalog update; roll back with set_chunk_time_interval(..., INTERVAL '1 minute'), which only changes the size of chunks created afterwards.
Not measured: the merge step on the old chunks.
ANS
