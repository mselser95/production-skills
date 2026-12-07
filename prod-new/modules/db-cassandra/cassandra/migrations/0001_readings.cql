-- 0001: time series, one partition per device per day (bounded: at most one reading per second per device = 86 400 rows).
-- Query: "readings of one device over a time range inside one day" -> partition key (device_id, day), clustering ts DESC.
-- TWCS with 1-day windows because rows are append-only and expire together (default_time_to_live 30 days): whole sstables
-- drop once every row in them is expired, so TTL never produces a tombstone storm. gc_grace_seconds is kept at 10 days (the
-- default): lowering it is only safe where repairs run more often than it (see README).
CREATE TABLE IF NOT EXISTS app.readings_by_device_day (
  device_id text,
  day date,
  ts timestamp,
  metric text,
  value double,
  PRIMARY KEY ((device_id, day), ts)
) WITH CLUSTERING ORDER BY (ts DESC)
  AND compaction = {'class': 'TimeWindowCompactionStrategy', 'compaction_window_unit': 'DAYS', 'compaction_window_size': 1}
  AND default_time_to_live = 2592000
  AND gc_grace_seconds = 864000
  AND comment = 'time series, one partition per device per day';
