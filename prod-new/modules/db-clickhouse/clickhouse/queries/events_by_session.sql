-- Hot query 3: one session id (high cardinality, not a prefix of ORDER BY): the bloom-filter skip index idx_session prunes granules.
SELECT event_time, tenant_id, event_type
FROM app.events
WHERE session_id = {session:String};
