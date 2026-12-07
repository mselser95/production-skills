-- query: readings_range
-- consistency: LOCAL_QUORUM
-- bind: 'dev-1', '2026-12-07', '2026-12-07 00:00:00+0000', '2026-12-07 23:59:59+0000'
SELECT ts, metric, value FROM app.readings_by_device_day WHERE device_id = ? AND day = ? AND ts >= ? AND ts < ? ORDER BY ts DESC LIMIT 500;
