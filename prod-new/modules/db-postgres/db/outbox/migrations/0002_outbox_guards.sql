-- 0002_outbox_guards.sql - two triggers that make the table's rules hold for EVERY writer.
--
-- INSERT: the bookkeeping columns are forced, whatever the statement said. An application bug or a hostile
-- INSERT cannot create a row that is already "published" (silently dropped), set an old txid to jump the
-- relay's horizon, or pre-poison a row.
-- DELETE: a row that was never published cannot be deleted by the relay role or anyone with plain DELETE: the cleanup
-- statement's own predicate is a first line, this is the second (a bug or a mutation of the cleanup fails loudly
-- instead of dropping events). To discard a poison row an operator marks it published (a bookkeeping UPDATE) and
-- the cleanup removes it after the retention; a superuser who truly must delete it sets session_replication_role.
-- INSERT also enforces per-key order in the database: it takes a transaction-scoped advisory lock on the key
-- (hashtextextended of the key; two keys that collide only serialise a little more, nothing else) and REFUSES a seq
-- that is not greater than the key's current maximum. Two writers racing on one key therefore commit in seq order,
-- or the loser fails with check_violation and its whole transaction (business row included) rolls back. The lock
-- is held to the end of the transaction, so keep it short; the application role's lock_timeout (2 s) bounds the wait.
-- Under REPEATABLE READ or SERIALIZABLE the max(seq) read could come from a snapshot taken before the lock wait, so a LOWER seq
-- could commit after a higher one: those isolation levels are refused. One transaction that inserts several keys takes their
-- locks in insertion order: two such transactions in opposite orders deadlock (the server detects it and aborts one, as
-- deadlock_detected); a writer that inserts several keys sorts them first. `head` is set here: true iff the key has no unpublished row.
-- After the cleanup deletes every row of a key, the key's maximum starts over: seq is only compared among live rows.
-- UPDATE: only delivery bookkeeping may change (published_at, status, attempts, next_attempt_at, last_error).
-- The relay role holds UPDATE on the whole table (a grant cannot name columns for tables created later); this
-- trigger is what keeps the event itself immutable.
-- SECURITY DEFINER (search_path pinned, as the runner requires): the application role has no SELECT on the table, and the
-- guard must read the key's maximum seq. It runs as the table's owner, it is not executable by PUBLIC (the schema's default
-- privileges revoke that) and a trigger function needs no EXECUTE by the invoking role.
-- ONE derivation of the per-key lock, used by the insert guard, the promotion and the relay's mark, so they cannot drift apart:
-- inserting under a key, promoting the key's next head and publishing the key's head are serialised per key (a hash collision of two
-- keys only serialises them a little more).
CREATE FUNCTION outbox.key_lock_id(k text) RETURNS bigint LANGUAGE sql IMMUTABLE AS $$ SELECT hashtextextended(k, 0) $$;
CREATE FUNCTION outbox.lock_key(k text) RETURNS void LANGUAGE sql AS $$ SELECT pg_advisory_xact_lock(outbox.key_lock_id(k)) $$;
CREATE FUNCTION outbox.try_lock_key(k text) RETURNS boolean LANGUAGE sql AS $$ SELECT pg_try_advisory_xact_lock(outbox.key_lock_id(k)) $$;

CREATE FUNCTION outbox.guard_insert() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $fn$
BEGIN
  PERFORM outbox.lock_key(NEW.key);
  IF NEW.seq <= (SELECT max(o.seq) FROM outbox.outbox AS o WHERE o.key = NEW.key) THEN
    RAISE EXCEPTION 'outbox: seq % of key % is not greater than the key''s current maximum (a writer must take seq under the aggregate lock)', NEW.seq, NEW.key
      USING ERRCODE = 'check_violation';
  END IF;
  IF current_setting('transaction_isolation') <> 'read committed' THEN
    RAISE EXCEPTION 'outbox: insert under % isolation is refused (the guard reads the key''s maximum seq after waiting for its lock; only READ COMMITTED sees the winner''s commit)', current_setting('transaction_isolation')
      USING ERRCODE = 'invalid_transaction_state';
  END IF;
  NEW.head := NOT EXISTS (SELECT 1 FROM outbox.outbox AS u WHERE u.key = NEW.key AND u.published_at IS NULL);
  NEW.txid := pg_current_xact_id();
  NEW.created_at := now();
  NEW.status := 'pending';
  NEW.attempts := 0;
  NEW.next_attempt_at := now();
  NEW.last_error := NULL;
  NEW.published_at := NULL;
  RETURN NEW;
END
$fn$;

-- A new function is executable by PUBLIC by default, and a schema-level default privilege cannot take that away (it only adds).
-- The definer guard is therefore revoked explicitly; a trigger function needs no EXECUTE by the role whose insert fires it.
REVOKE EXECUTE ON FUNCTION outbox.guard_insert() FROM PUBLIC;

CREATE TRIGGER outbox_guard_insert BEFORE INSERT ON outbox.outbox
  FOR EACH ROW EXECUTE FUNCTION outbox.guard_insert();

CREATE FUNCTION outbox.guard_update() RETURNS trigger LANGUAGE plpgsql AS $fn$
BEGIN
  IF NEW.id IS DISTINCT FROM OLD.id OR NEW.txid IS DISTINCT FROM OLD.txid OR NEW.key IS DISTINCT FROM OLD.key
     OR NEW.seq IS DISTINCT FROM OLD.seq OR NEW.topic IS DISTINCT FROM OLD.topic
     OR NEW.event_type IS DISTINCT FROM OLD.event_type OR NEW.payload IS DISTINCT FROM OLD.payload
     OR NEW.headers IS DISTINCT FROM OLD.headers OR NEW.dedup_key IS DISTINCT FROM OLD.dedup_key
     OR NEW.created_at IS DISTINCT FROM OLD.created_at
     OR (OLD.published_at IS NOT NULL AND NEW.published_at IS NULL) THEN
    RAISE EXCEPTION 'outbox rows are immutable: only published_at (set once, never cleared), status, attempts, next_attempt_at, last_error and head may change'
      USING ERRCODE = 'integrity_constraint_violation';
  END IF;
  IF NEW.head IS DISTINCT FROM OLD.head AND pg_trigger_depth() < 2 AND NOT pg_has_role(current_user, 'app_owner', 'member') THEN
    -- `head` moves only through the table's own triggers (promote_head runs one trigger level deeper than a statement of a role),
    -- or by the table owner repairing it under the key lock (README, runbook). A role holding plain UPDATE (the relay) cannot set it.
    RAISE EXCEPTION 'outbox: head is maintained by the table''s triggers and cannot be set directly' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NEW.published_at IS NOT NULL THEN
    NEW.head := false;                 -- a published row is no longer a head (promote_head moves the flag to the key's next row)
  END IF;
  RETURN NEW;
END
$fn$;

CREATE TRIGGER outbox_guard_update BEFORE UPDATE ON outbox.outbox
  FOR EACH ROW EXECUTE FUNCTION outbox.guard_update();

CREATE FUNCTION outbox.guard_delete() RETURNS trigger LANGUAGE plpgsql AS $fn$
BEGIN
  IF OLD.published_at IS NULL THEN
    RAISE EXCEPTION 'outbox row % was never published and cannot be deleted (mark it published to discard it)', OLD.id
      USING ERRCODE = 'integrity_constraint_violation';
  END IF;
  RETURN OLD;
END
$fn$;

CREATE TRIGGER outbox_guard_delete BEFORE DELETE ON outbox.outbox
  FOR EACH ROW EXECUTE FUNCTION outbox.guard_delete();

-- When a head is published (or discarded by marking it published), the key's next unpublished row becomes the head, in the same
-- transaction, so there is never a moment in which a key with unpublished rows has no head that a relay could claim.
CREATE FUNCTION outbox.promote_head() RETURNS trigger LANGUAGE plpgsql AS $fn$
BEGIN
  -- Take the key's lock FIRST: a writer that inserted this key's next row and has not committed holds it, so the promotion waits for
  -- that writer and then sees its row; a writer that arrives later waits for us and then sees this row published (head = true).
  -- Without the lock the promotion could run while the new row is invisible, and the key would never get a head again.
  PERFORM outbox.lock_key(NEW.key);
  UPDATE outbox.outbox SET head = true
   WHERE id = (SELECT n.id FROM outbox.outbox AS n WHERE n.key = NEW.key AND n.published_at IS NULL ORDER BY n.seq LIMIT 1)
     AND NOT head;
  RETURN NULL;
END
$fn$;

CREATE TRIGGER outbox_promote_head AFTER UPDATE OF published_at ON outbox.outbox
  FOR EACH ROW WHEN (OLD.published_at IS NULL AND NEW.published_at IS NOT NULL) EXECUTE FUNCTION outbox.promote_head();
