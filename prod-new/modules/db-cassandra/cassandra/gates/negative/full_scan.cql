-- query: full_scan
-- expect: partition_key
-- consistency: LOCAL_QUORUM
-- bind: 'dev-1'
SELECT ts, value FROM app.readings_by_device_day WHERE device_id = ? LIMIT 10;
