SELECT event_time, event_type
FROM telemetry.events
WHERE user_id = 88123
ORDER BY event_time DESC
LIMIT 100;
