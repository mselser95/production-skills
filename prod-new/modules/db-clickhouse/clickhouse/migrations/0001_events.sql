-- 0001_events.sql - the fact table. Reasoning is in the comments because the layout cannot be changed cheaply later.
-- ORDER BY is the PRIMARY INDEX (a sparse index: one mark per 8192 rows), not a uniqueness rule. Put the column every hot query filters
--   on, with LOW cardinality, first (tenant_id, then event_type), the time column next, and a high-cardinality tiebreaker last. A
--   query that does not filter on the leading columns still works but reads more granules (see the projection below).
-- PARTITION BY month: partitions are for DROPPING and moving data in bulk (TTL, backup), not for speed. Keep the partition count in the
--   tens to low hundreds; a day-level partition on a small table is the usual way to hit "too many parts".
-- TTL: rows older than 13 months are removed by background merges; ttl_only_drop_parts = 1 drops whole expired partitions instead of
--   rewriting parts. A projection (by_user) re-sorts a copy of the data for the query that filters by user_id. A skip index
--   (idx_session, bloom filter) prunes granules for an equality on a high-cardinality column that is not in ORDER BY.
CREATE TABLE IF NOT EXISTS app.events
(
    tenant_id   UInt32,
    event_type  LowCardinality(String),
    event_time  DateTime('UTC'),
    event_id    UInt64,
    user_id     UInt64,
    session_id  String,
    amount      Decimal(18, 4),
    PROJECTION by_user (SELECT * ORDER BY user_id, event_time),
    INDEX idx_session session_id TYPE bloom_filter(0.01) GRANULARITY 4
)
ENGINE = MergeTree
PARTITION BY toYYYYMM(event_time)
ORDER BY (tenant_id, event_type, event_time, event_id)
TTL event_time + INTERVAL 13 MONTH DELETE
SETTINGS ttl_only_drop_parts = 1, index_granularity = 8192;
