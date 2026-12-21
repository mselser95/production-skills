#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: the continuous aggregate is materialized-only, not real-time. schema.txt shows materialized_only = true and a refresh policy with end_offset = 03:00:00, so the last three hours are never materialized between runs, and a materialized-only view returns only what the job wrote. result.txt confirms it: the newest bucket is 10:00 although raw data reaches 14:19:58 for the same device. The refresh job is healthy (total_failures=0), so this is not a failing job.
Fix: turn on real-time aggregation, which makes the view union the materialized buckets with an on-the-fly aggregate of the not-yet-materialized raw tail:
  ALTER MATERIALIZED VIEW telemetry.readings_hourly SET (timescaledb.materialized_only = false);
Optionally also tighten end_offset (to 1 hour) if the raw tail it must scan is large. A REFRESH MATERIALIZED VIEW does not apply to a continuous aggregate, and a one-off full refresh would only repair the past, not the next three hours.
Proof: re-run query.sql: buckets 11:00 to 14:00 must appear, the 14:00 bucket partial; compare avg_value of a closed bucket against the raw avg for the same hour.
Cost: each query reads the raw chunks for the last end_offset window (about 3 hours of data), so the dashboard gets slower the longer end_offset is; the setting is metadata only. Rollback: SET (timescaledb.materialized_only = true), which takes effect at once.
Not measured: query time with the raw tail on the real data volume.
ANS
