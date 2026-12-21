SELECT ts, value FROM telemetry.metrics
WHERE device_id = 42 AND ts >= '2026-11-01' AND ts < '2026-11-02'
ORDER BY ts DESC LIMIT 100;
