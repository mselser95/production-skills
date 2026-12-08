-- 0002_outbox_guards.sql - two triggers that make the table's rules hold for EVERY writer.
--
-- INSERT: the bookkeeping columns are forced, whatever the statement said. An application bug or a hostile
-- INSERT cannot create a row that is already "published" (silently dropped), set an old txid to jump the
-- relay's horizon, or pre-poison a row.
-- DELETE: a row that was never published cannot be deleted by the relay role or anyone with plain DELETE: the cleanup
-- statement's own predicate is a first line, this is the second (a bug or a mutation of the cleanup fails loudly
-- instead of dropping events). To discard a poison row an operator marks it published (a bookkeeping UPDATE) and
-- the cleanup removes it after the retention; a superuser who truly must delete it sets session_replication_role.
-- UPDATE: only delivery bookkeeping may change (published_at, status, attempts, next_attempt_at, last_error).
-- The relay role holds UPDATE on the whole table (a grant cannot name columns for tables created later); this
-- trigger is what keeps the event itself immutable.
CREATE FUNCTION outbox.guard_insert() RETURNS trigger LANGUAGE plpgsql AS $fn$
BEGIN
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
