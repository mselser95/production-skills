-- 0002_jobs_functions.sql - the whole queue protocol, in the database, once. The Go and the Python code call these
-- functions and contain no SQL of their own, so the two languages and the live lane cannot drift apart.
--
-- Every function that reads the clock uses now(): call them in AUTOCOMMIT (their own transaction), never inside a long
-- transaction; the claim must never be held open while a handler runs.

-- enqueue: call it on the SAME connection and in the SAME transaction as the business write. Returns the id, or NULL when a
-- unique_key refused a duplicate of an active job. The NOTIFY is delivered only if the transaction commits; it is a wake-up
-- hint and nothing reads it as the truth (workers also poll). Delete the pg_notify line to turn it off.
CREATE FUNCTION jobs.enqueue(p_queue text, p_kind text, p_payload jsonb DEFAULT '{}'::jsonb,
                             p_run_at timestamptz DEFAULT now(), p_priority smallint DEFAULT 0,
                             p_max_attempts integer DEFAULT 5, p_unique_key text DEFAULT NULL)
RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE
  v_id bigint;
BEGIN
  INSERT INTO jobs.job (queue, kind, payload, run_at, priority, max_attempts, unique_key)
  VALUES (p_queue, p_kind, p_payload, p_run_at, p_priority, p_max_attempts, p_unique_key)
  ON CONFLICT (queue, unique_key) WHERE unique_key IS NOT NULL AND state IN ('ready', 'running') DO NOTHING
  RETURNING id INTO v_id;
  IF v_id IS NOT NULL AND p_run_at <= now() THEN
    PERFORM pg_notify('jobs', p_queue);
  END IF;
  RETURN v_id;
END
$$;

-- claim: up to p_limit ready jobs whose run_at has come, best first (priority, then run_at, then id), each locked with
-- FOR UPDATE SKIP LOCKED so concurrent workers never wait on or take the same row, and leased to p_owner for p_lease.
-- attempts is incremented AT CLAIM: a worker that dies after claiming has used an attempt, which bounds a poison job.
-- The (id, attempts) the caller gets back is its fencing token for complete / fail / heartbeat.
CREATE FUNCTION jobs.claim(p_queue text, p_owner text, p_lease interval, p_limit integer DEFAULT 1)
RETURNS SETOF jobs.job LANGUAGE sql AS $$
  WITH picked AS (
    SELECT id FROM jobs.job
    WHERE queue = p_queue AND state = 'ready' AND run_at <= now()
    ORDER BY priority DESC, run_at, id
    LIMIT p_limit
    FOR UPDATE SKIP LOCKED)
  UPDATE jobs.job j
  SET state = 'running', attempts = j.attempts + 1, lease_owner = p_owner, lease_until = now() + p_lease, updated_at = now()
  FROM picked WHERE j.id = picked.id
  RETURNING j.*;
$$;

-- heartbeat: extend the lease of a job this worker still holds (same owner, same attempt). false = the lease was lost.
CREATE FUNCTION jobs.heartbeat(p_id bigint, p_owner text, p_attempt integer, p_lease interval)
RETURNS boolean LANGUAGE sql AS $$
  WITH u AS (
    UPDATE jobs.job SET lease_until = greatest(lease_until, now() + p_lease), updated_at = now()
    WHERE id = p_id AND state = 'running' AND lease_owner = p_owner AND attempts = p_attempt
    RETURNING 1)
  SELECT EXISTS (SELECT 1 FROM u);
$$;

-- complete: running -> done, only for the holder of the current attempt. false = the lease was lost (the job was reaped and
-- may be running elsewhere): the result of this run is discarded, its side effects may already have happened.
CREATE FUNCTION jobs.complete(p_id bigint, p_owner text, p_attempt integer)
RETURNS boolean LANGUAGE sql AS $$
  WITH u AS (
    UPDATE jobs.job
    SET state = 'done', lease_owner = NULL, lease_until = NULL, finished_at = now(), updated_at = now()
    WHERE id = p_id AND state = 'running' AND lease_owner = p_owner AND attempts = p_attempt
    RETURNING 1)
  SELECT EXISTS (SELECT 1 FROM u);
$$;

-- fail: the handler raised. Back to ready after p_retry_in (the CALLER computes the jittered backoff), or to dead when no
-- attempt is left or the error is not retryable. Returns the new state, or NULL when the lease was lost.
CREATE FUNCTION jobs.fail(p_id bigint, p_owner text, p_attempt integer, p_error text, p_retry_in interval,
                          p_retryable boolean DEFAULT true)
RETURNS text LANGUAGE sql AS $$
  UPDATE jobs.job
  SET state = CASE WHEN NOT p_retryable OR attempts >= max_attempts THEN 'dead' ELSE 'ready' END,
      run_at = CASE WHEN NOT p_retryable OR attempts >= max_attempts THEN run_at ELSE now() + p_retry_in END,
      finished_at = CASE WHEN NOT p_retryable OR attempts >= max_attempts THEN now() END,
      lease_owner = NULL, lease_until = NULL, last_error = left(p_error, 2000), updated_at = now()
  WHERE id = p_id AND state = 'running' AND lease_owner = p_owner AND attempts = p_attempt
  RETURNING state;
$$;

-- reap: running jobs whose lease expired (the worker crashed, hung or lost its connection) go back to ready, or to dead when
-- their attempts are used up. One row per job moved, so the caller can count lease expiries per queue. Run it from every
-- worker on a timer; SKIP LOCKED makes concurrent reapers harmless.
CREATE FUNCTION jobs.reap(p_limit integer DEFAULT 100)
RETURNS TABLE (job_id bigint, job_queue text, new_state text) LANGUAGE sql AS $$
  WITH expired AS (
    SELECT id FROM jobs.job WHERE state = 'running' AND lease_until < now()
    ORDER BY lease_until LIMIT p_limit
    FOR UPDATE SKIP LOCKED)
  UPDATE jobs.job j
  SET state = CASE WHEN j.attempts >= j.max_attempts THEN 'dead' ELSE 'ready' END,
      run_at = now(),
      finished_at = CASE WHEN j.attempts >= j.max_attempts THEN now() END,
      lease_owner = NULL, lease_until = NULL, last_error = 'lease expired', updated_at = now()
  FROM expired WHERE j.id = expired.id
  RETURNING j.id, j.queue, j.state;
$$;

-- requeue: an OPERATOR puts a dead job back (after fixing its cause). The only place attempts goes back to 0.
CREATE FUNCTION jobs.requeue(p_id bigint)
RETURNS boolean LANGUAGE sql AS $$
  WITH u AS (
    UPDATE jobs.job
    SET state = 'ready', attempts = 0, run_at = now(), finished_at = NULL, updated_at = now()
    WHERE id = p_id AND state = 'dead'
    RETURNING 1)
  SELECT EXISTS (SELECT 1 FROM u);
$$;

-- purge: delete finished jobs in BATCHES (one short transaction each; call until it returns 0). done and dead have their own age.
CREATE FUNCTION jobs.purge(p_done_older interval, p_dead_older interval, p_batch integer DEFAULT 1000)
RETURNS integer LANGUAGE sql AS $$
  WITH doomed AS (
    SELECT id FROM jobs.job
    WHERE (state = 'done' AND finished_at < now() - p_done_older)
       OR (state = 'dead' AND finished_at < now() - p_dead_older)
    ORDER BY finished_at LIMIT p_batch
    FOR UPDATE SKIP LOCKED),
  d AS (DELETE FROM jobs.job j USING doomed WHERE j.id = doomed.id RETURNING 1)
  SELECT count(*)::integer FROM d;
$$;

-- ready_age: what the queue-age alert reads. Scans the ready entries of job_claim_idx only: its cost is the backlog, which is
-- when you want it; scrape it every 30 s, not every second.
CREATE VIEW jobs.ready_age AS
  SELECT queue,
         count(*) FILTER (WHERE run_at <= now()) AS ready,
         count(*) FILTER (WHERE run_at > now()) AS scheduled,
         COALESCE(EXTRACT(EPOCH FROM now() - min(run_at) FILTER (WHERE run_at <= now())), 0)::double precision AS oldest_ready_age_seconds
  FROM jobs.job WHERE state = 'ready' GROUP BY queue;
