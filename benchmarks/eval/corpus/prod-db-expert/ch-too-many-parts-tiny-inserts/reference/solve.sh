#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: every INSERT creates one data part, and 900 single-row inserts per second create parts far faster than the background merges can fold them. ingest.txt: one row per statement from 420 pods. parts.txt: the open partition 20261219 holds 3,071 active parts with an average of 1.1 rows each, while system.part_log shows NewPart about 900/s against MergeParts about 6/s. At the 3000-part insert limit the server refuses writes: errors.txt, Code: 252 Too many parts (3071 with average size of 1.02 KiB).
Fix: make the server batch the rows, with durable acknowledgement, on the insert itself:
  INSERT INTO ingest.clicks (ts, user_id, url) SETTINGS async_insert = 1, wait_for_async_insert = 1 VALUES (now(), 8812, '/pricing');
(or the same two settings on the application's user profile). The server then buffers rows from many clients and writes one part per flush instead of one per statement. The alternative is client-side batching of 10,000 to 100,000 rows or one flush per second per pod, which is more work in 420 pods.
Proof: after the change watch system.parts (active_parts for partition 20261219 should fall back to tens and stay there, with average rows per part in the thousands) and system.part_log (NewPart rate should drop from about 900/s to a few per second, MergeParts keeping pace), and the Code: 252 errors should stop in the application logs.
Cost and rollback: rows wait up to the async flush interval (default 200 ms to 1 s) before they are visible, and the insert latency grows by that wait; setting wait_for_async_insert = 1 keeps the acknowledgement honest, so a crash does not lose acknowledged rows. Roll back by removing the SETTINGS clause. Do not raise the part limits or run OPTIMIZE TABLE: they only move the cliff, the cause is the part rate.
Not measured: the flush interval needed for the real latency budget.
ANS
