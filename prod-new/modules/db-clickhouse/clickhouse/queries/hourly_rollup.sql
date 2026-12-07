-- Hot query 4: the dashboard. Reads the rollup, never the fact table. sum() because SummingMergeTree merges are eventual.
SELECT hour, sum(events) AS events, sum(amount) AS amount
FROM app.events_hourly
WHERE tenant_id = {tenant:UInt32} AND hour >= {from:DateTime} AND hour < {to:DateTime}
GROUP BY hour
ORDER BY hour;
