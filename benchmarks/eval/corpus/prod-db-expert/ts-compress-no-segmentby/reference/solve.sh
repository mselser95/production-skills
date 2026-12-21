#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: the compression settings have no segmentby column (schema.txt: segmentby_column_index=NULL for device_id), so every compressed batch of 1000 rows mixes all devices. The plan shows it: Vectorized Filter: (device_id = 42) with Rows Removed by Filter: 431900 and Batches decompressed: 432, i.e. every batch of the day's chunk is decompressed to find 100 rows of one device (shared read=9410).
Fix: segment by the filter column, order by time inside it, then rewrite the already compressed chunks, because the setting applies only to chunks compressed after it:
  ALTER TABLE telemetry.metrics SET (timescaledb.compress_segmentby = 'device_id', timescaledb.compress_orderby = 'ts DESC');
  -- then for each existing compressed chunk, in a maintenance window, one at a time:
  SELECT decompress_chunk(c, true) FROM show_chunks('telemetry.metrics', older_than => INTERVAL '7 days') c;  -- or recompress per chunk
  SELECT compress_chunk(c, true) FROM show_chunks('telemetry.metrics', older_than => INTERVAL '7 days') c;
A btree index on device_id does not help a compressed chunk (the index is on the uncompressed shape, and the compressed batches are what is scanned).
Proof: re-run EXPLAIN (ANALYZE, BUFFERS) of query.sql after a chunk is recompressed: Batches decompressed should fall from 432 to one or two (only device 42's batches), Rows Removed by Filter to about zero, buffers from thousands to tens; compare execution time over several runs.
Cost and rollback: recompression is I/O and CPU heavy and needs free disk for the chunk while it is rewritten; the chunk is locked during its own rewrite, so go chunk by chunk off-peak. Rollback: set the previous (empty) segmentby and recompress again.
Not measured: compression ratio change (more segments with few rows each compress worse).
ANS
