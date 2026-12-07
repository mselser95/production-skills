-- 0002_events_hourly.sql - the rollup target. SummingMergeTree collapses rows with the same ORDER BY key at merge time by summing the
-- numeric columns, so READ it with sum(...) GROUP BY (merges are eventual, a read may see several rows per key).
CREATE TABLE IF NOT EXISTS app.events_hourly
(
    tenant_id  UInt32,
    event_type LowCardinality(String),
    hour       DateTime('UTC'),
    events     UInt64,
    amount     Decimal(18, 4)
)
ENGINE = SummingMergeTree
PARTITION BY toYYYYMM(hour)
ORDER BY (tenant_id, event_type, hour)
TTL hour + INTERVAL 25 MONTH DELETE
SETTINGS ttl_only_drop_parts = 1;
