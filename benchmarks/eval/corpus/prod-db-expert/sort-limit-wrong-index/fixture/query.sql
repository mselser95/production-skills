SELECT id, subject, created_at
FROM app.messages
WHERE tenant_id = 8123
ORDER BY created_at DESC
LIMIT 20;
