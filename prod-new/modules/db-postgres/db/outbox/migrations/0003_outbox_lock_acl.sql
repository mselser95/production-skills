-- 0003_outbox_lock_acl.sql - who may hold a key's advisory lock.
--
-- 0002 created outbox.lock_key and outbox.try_lock_key executable by PUBLIC (a new function is, and a schema default privilege cannot take that
-- away): any role with USAGE on the schema could take any key's transaction-scoped advisory lock and hold it until its own transaction ended,
-- blocking that key's writers (2 s lock_timeout, then a rolled-back business transaction) and parking the key's publication. The two functions are
-- now executable by their owner (the migrator that created them: it repairs a key under its lock, RUNBOOK) and by the relay role, which needs both:
-- the mark's try-lock (relay.py LOCK_SQL) and the promote_head trigger, which runs as the role that marks. The writer role needs NO grant: the
-- insert guard is SECURITY DEFINER and takes the lock as its owner. outbox.key_lock_id stays public on purpose: it is a pure hash of the key.
-- An existing database at the previous release gets exactly this one migration (the runner applies it, nothing else changes).
REVOKE EXECUTE ON FUNCTION outbox.lock_key(text) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION outbox.try_lock_key(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION outbox.lock_key(text) TO app_outbox_relay;
GRANT EXECUTE ON FUNCTION outbox.try_lock_key(text) TO app_outbox_relay;
