#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: the aggregate's refresh window reaches back further than the raw data's retention. policies.txt: refresh start_offset = 90 days, but the raw table drops chunks after 30 days (drop_after = 30 days). A nightly backfill invalidates old buckets; the next refresh recomputes every invalidated bucket in the 90-day window from raw data that no longer exists, finds nothing, and deletes the materialized rows. counts.txt shows exactly that: weeks before 2026-10-12 are 0 and the boundary week has 352 of 33600, while the same query a month ago returned 33600 for each of them.
Fix: keep the refresh window inside the retention window, then protect the history with its own, longer retention on the aggregate:
  SELECT remove_continuous_aggregate_policy('telemetry.readings_hourly');
  SELECT add_continuous_aggregate_policy('telemetry.readings_hourly', start_offset => INTERVAL '25 days', end_offset => INTERVAL '1 hour', schedule_interval => INTERVAL '1 hour');
  SELECT add_retention_policy('telemetry.readings_hourly', INTERVAL '2 years');
Do NOT run refresh_continuous_aggregate with a NULL, NULL window: it would recompute from the missing raw data and wipe more history. The deleted weeks cannot be recomputed from this database: restore them from a backup or a replica that still has the raw chunks (the evidence is the zero counts).
Proof: after the change, run the counts query across a nightly backfill and check that the weeks from 2026-10-12 onward keep their counts; check timescaledb_information.jobs for both policies.
Cost and rollback: metadata only; rollback is re-adding the old offsets, which restores the data loss, so keep the 25-day window.
Not measured: how much of the old history survives in a backup.
ANS
