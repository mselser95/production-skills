-- query: readings_latest
-- consistency: LOCAL_QUORUM
-- bind: 'dev-1', '2026-12-07'
SELECT ts, metric, value FROM app.readings_by_device_day WHERE device_id = ? AND day = ? LIMIT 1;
