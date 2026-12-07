-- Hot query 2: one user across tenants. user_id is not in ORDER BY, so the projection by_user (ordered by user_id) serves it.
SELECT event_time, tenant_id, event_type, amount
FROM app.events
WHERE user_id = {user:UInt64}
ORDER BY event_time DESC
LIMIT 50;
