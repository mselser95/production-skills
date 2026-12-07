-- 0003_events_hourly_mv.sql - the materialized view is an INSERT trigger: it runs on every block inserted into app.events and writes
-- its SELECT into app.events_hourly. It sees only NEW blocks, never rows that were there before it was created (backfill by hand
-- with INSERT ... SELECT, once, before creating the view). TO <table> keeps the rollup a normal table that can be backed up.
CREATE MATERIALIZED VIEW IF NOT EXISTS app.events_hourly_mv TO app.events_hourly AS
SELECT tenant_id, event_type, toStartOfHour(event_time) AS hour, count() AS events, sum(amount) AS amount
FROM app.events
GROUP BY tenant_id, event_type, hour;
