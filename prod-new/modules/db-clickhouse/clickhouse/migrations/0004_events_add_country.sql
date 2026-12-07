-- 0004_events_add_country.sql - forward-only change: add a column. A column added with a DEFAULT is metadata-only; old parts are not
-- rewritten and read the default.
ALTER TABLE app.events ADD COLUMN IF NOT EXISTS country LowCardinality(String) DEFAULT '';
