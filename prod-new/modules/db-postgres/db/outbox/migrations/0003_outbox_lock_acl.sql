-- 0003_outbox_lock_acl.sql - who may call the key-lock WRAPPERS.
--
-- 0002 created outbox.lock_key and outbox.try_lock_key executable by PUBLIC (a new function is, and a schema default privilege cannot take that
-- away). They are now executable by their owner (the migrator that created them: it repairs a key under its lock, RUNBOOK) and by the relay role, which
-- needs both: the mark's try-lock (relay.py LOCK_SQL) and the promote_head trigger, which runs as the role that marks. The writer role needs NO grant:
-- the insert guard is SECURITY DEFINER and takes the lock as its owner. outbox.key_lock_id stays public on purpose: it is a pure hash of the key, and
-- revoking it would hide nothing (the hash is hashtextextended(key, 0), anyone can compute it).
-- THIS IS NOT, BY ITSELF, ACCESS CONTROL ON THE LOCK: the lock is an ordinary advisory lock and the built-in functions that take it
-- (pg_advisory_xact_lock and the rest) are executable by every role, so a role could take any key's lock around these wrappers. Closing that is
-- bootstrap/outbox-roles.sql (superuser work: the functions live in pg_catalog), which revokes the built-ins from PUBLIC in this database and grants them to the
-- relay and the migrator only; README, "Who can hold a key's lock". An existing database at the previous release gets exactly this one migration.
REVOKE EXECUTE ON FUNCTION outbox.lock_key(text) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION outbox.try_lock_key(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION outbox.lock_key(text) TO app_outbox_relay;
GRANT EXECUTE ON FUNCTION outbox.try_lock_key(text) TO app_outbox_relay;
