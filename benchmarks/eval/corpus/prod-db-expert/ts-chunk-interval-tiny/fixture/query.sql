SELECT avg(value) FROM telemetry.readings
WHERE device_id = 42 AND ts >= now() - interval '15 minutes';
