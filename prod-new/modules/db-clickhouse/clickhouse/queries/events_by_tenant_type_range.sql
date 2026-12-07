-- Hot query 1: one tenant, one event type, a time window. Leading columns of ORDER BY: the primary index prunes granules; the partition key prunes months.
SELECT event_time, event_id, user_id, amount
FROM app.events
WHERE tenant_id = {tenant:UInt32} AND event_type = {etype:String} AND event_time >= {from:DateTime} AND event_time < {to:DateTime}
ORDER BY event_time
LIMIT 100;
