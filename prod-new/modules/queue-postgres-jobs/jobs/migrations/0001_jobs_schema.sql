-- 0001_jobs_schema.sql - the durable job queue: one table, its indexes, its storage settings and its state guard.
--
-- One row = one job. Life cycle (the ONLY transitions; the trigger below refuses every other one, the same table is in
-- jobs/py/pgjobs/state.py and jobs/go/core/state.go, and the live lane proves the refusal):
--
--     ready --claim--> running --complete--> done
--       ^                |  \--fail, attempts left, or lease expired, attempts left--> ready (run_at = now + backoff)
--       |                \----fail with no attempts left, non-retryable, or lease expired with none left--> dead
--       \---- requeue (an operator) ---- dead
--
-- A job is enqueued with jobs.enqueue (0002) INSIDE the transaction of the business write it belongs to: both commit
-- or neither does. Delivery is AT LEAST ONCE (jobs/README.md): the handler must be idempotent.
CREATE SCHEMA IF NOT EXISTS jobs;

CREATE TABLE jobs.job (
  id           bigint      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  queue        text        NOT NULL DEFAULT 'default' CHECK (queue ~ '^[a-z0-9][a-z0-9_.-]{0,62}$'),
  kind         text        NOT NULL CHECK (kind <> '' AND octet_length(kind) <= 128),
  payload      jsonb       NOT NULL DEFAULT '{}'::jsonb,
  state        text        NOT NULL DEFAULT 'ready' CHECK (state IN ('ready', 'running', 'done', 'dead')),
  priority     smallint    NOT NULL DEFAULT 0 CHECK (priority BETWEEN -100 AND 100),
  attempts     integer     NOT NULL DEFAULT 0 CHECK (attempts >= 0),
  max_attempts integer     NOT NULL DEFAULT 5 CHECK (max_attempts BETWEEN 1 AND 50),
  run_at       timestamptz NOT NULL DEFAULT now(),
  lease_owner  text,
  lease_until  timestamptz,
  unique_key   text        CHECK (unique_key IS NULL OR (unique_key <> '' AND octet_length(unique_key) <= 512)),
  last_error   text        CHECK (last_error IS NULL OR octet_length(last_error) <= 8192),
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now(),
  finished_at  timestamptz,
  CONSTRAINT job_attempts_bounded CHECK (attempts <= max_attempts),
  CONSTRAINT job_lease_iff_running CHECK (
    (state = 'running' AND lease_owner IS NOT NULL AND lease_until IS NOT NULL)
    OR (state <> 'running' AND lease_owner IS NULL AND lease_until IS NULL)),
  CONSTRAINT job_finished_iff_terminal CHECK ((state IN ('done', 'dead')) = (finished_at IS NOT NULL))
)
-- A hot table: every job is updated 2-3 times. fillfactor leaves room on the page so those updates can stay on the page,
-- and autovacuum is triggered by ROW COUNT, not by 20 % of the table (jobs/OPERATIONS.md, "Bloat and vacuum").
WITH (fillfactor = 70,
      autovacuum_vacuum_scale_factor = 0.0, autovacuum_vacuum_threshold = 2000,
      autovacuum_analyze_scale_factor = 0.02, autovacuum_vacuum_cost_delay = 2);

-- The claim query (0002, jobs.claim) reads exactly this index: the ready jobs of one queue, best first.
CREATE INDEX job_claim_idx ON jobs.job (queue, priority DESC, run_at, id) WHERE state = 'ready';
-- The reaper finds expired leases here; a running job is rare, so the index is tiny.
CREATE INDEX job_lease_idx ON jobs.job (lease_until) WHERE state = 'running';
-- A unique key refuses a second ACTIVE job (ready or running) with the same key in the same queue; once the first is done
-- or dead the key is free again.
CREATE UNIQUE INDEX job_unique_key_idx ON jobs.job (queue, unique_key)
  WHERE unique_key IS NOT NULL AND state IN ('ready', 'running');
-- Retention (jobs.purge) deletes finished jobs oldest first.
CREATE INDEX job_finished_idx ON jobs.job (state, finished_at) WHERE state IN ('done', 'dead');

-- The state machine. Heartbeats and retries that leave the state alone pass; every other change must be in the table.
CREATE FUNCTION jobs.guard_transition() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.state = OLD.state THEN
    RETURN NEW;
  END IF;
  IF (OLD.state, NEW.state) IN (('ready', 'running'), ('running', 'ready'), ('running', 'done'),
                                ('running', 'dead'), ('dead', 'ready')) THEN
    RETURN NEW;
  END IF;
  RAISE EXCEPTION 'jobs: transition % -> % is not allowed', OLD.state, NEW.state USING ERRCODE = 'check_violation';
END
$$;

CREATE TRIGGER job_guard_transition BEFORE UPDATE OF state ON jobs.job
  FOR EACH ROW EXECUTE FUNCTION jobs.guard_transition();
