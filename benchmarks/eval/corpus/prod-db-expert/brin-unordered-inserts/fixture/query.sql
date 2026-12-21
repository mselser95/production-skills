SELECT id, payload FROM ingest.events
WHERE created_at >= '2026-12-01' AND created_at < '2026-12-01 00:10';
