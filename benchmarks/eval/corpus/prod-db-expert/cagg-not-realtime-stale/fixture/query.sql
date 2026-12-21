SELECT bucket, avg_value FROM telemetry.readings_hourly
WHERE device_id = 42 AND bucket >= now() - interval '6 hours'
ORDER BY bucket;
