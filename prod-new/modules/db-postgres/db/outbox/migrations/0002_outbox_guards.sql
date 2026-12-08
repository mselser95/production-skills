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
-- After the cleanup deletes every row of a key, the key's maximum starts over: seq is only compared among live rows.
-- UPDATE: only delivery bookkeeping may change (published_at, status, attempts, next_attempt_at, last_error).
-- The relay role holds UPDATE on the whole table (a grant cannot name columns for tables created later); this
-- trigger is what keeps the event itself immutable.
-- SECURITY DEFINER (search_path pinned, as the runner requires): the application role has no SELECT on the table, and the
-- guard must read the key's maximum seq. It runs as the table's owner, it is not executable by PUBLIC (the schema's default
-- privileges revoke that) and a trigger function needs no EXECUTE by the invoking role.
CREATE FUNCTION outbox.guard_insert() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $fn$
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended(NEW.key, 0));
  IF NEW.seq <= (SELECT max(o.seq) FROM outbox.outbox AS o WHERE o.key = NEW.key) THEN
    RAISE EXCEPTION 'outbox: seq % of key % is not greater than the key''s current maximum (a writer must take seq under the aggregate lock)', NEW.seq, NEW.key
      USING ERRCODE = 'check_violation';
  END IF;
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

CREATE TRIGGER outbox_guard_insert BEFORE INSERT ON outbox.outbox
  FOR EACH ROW EXECUTE FUNCTION outbox.guard_insert();

CREATE FUNCTION outbox.guard_update() RETURNS trigger LANGUAGE plpgsql AS $fn$
BEGIN
  IF NEW.id IS DISTINCT FROM OLD.id OR NEW.txid IS DISTINCT FROM OLD.txid OR NEW.key IS DISTINCT FROM OLD.key
     OR NEW.seq IS DISTINCT FROM OLD.seq OR NEW.topic IS DISTINCT FROM OLD.topic
     OR NEW.event_type IS DISTINCT FROM OLD.event_type OR NEW.payload IS DISTINCT FROM OLD.payload
     OR NEW.headers IS DISTINCT FROM OLD.headers OR NEW.dedup_key IS DISTINCT FROM OLD.dedup_key
     OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'outbox rows are immutable: only published_at, status, attempts, next_attempt_at and last_error may change'
      USING ERRCODE = 'integrity_constraint_violation';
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
