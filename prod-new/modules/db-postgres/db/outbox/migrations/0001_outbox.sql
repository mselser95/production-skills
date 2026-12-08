-- 0001_outbox.sql - the outbox table, its indexes and its storage settings.
--
-- One row = one event, written by the application INSIDE the same transaction as the business change it
-- describes (outbox/CLIENT.md). The relay (outbox/relay/relay.py) reads committed rows and publishes them.
--
-- Ordering columns. `id` is an identity: ids are handed out when a row is INSERTED, not when its
-- transaction COMMITS, so a long transaction can commit id 5 after id 6 was committed and published. Polling
-- "id greater than the last id I saw" would skip it forever. The relay therefore never uses id as a
-- cursor. It reads only rows whose `txid` (the inserting transaction's id) is below the oldest transaction
-- still running (pg_snapshot_xmin), so every transaction older than a published row has already finished,
-- and orders the claim by (txid, id): no row BECOMES eligible after a row with a higher (txid, id) was claimed.
-- That is eligibility, not publish order: publish order is NOT monotone (one head-of-line row per key per batch,
-- retries). `key` + `seq` carry the per-aggregate order, enforced by the insert guard (0002); the relay
-- publishes a key's rows in seq order, claiming only the row flagged `head`.
CREATE TABLE outbox.outbox (
  id              bigint      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  txid            xid8        NOT NULL DEFAULT pg_current_xact_id(),
  key             text        NOT NULL CHECK (key <> '' AND octet_length(key) <= 512),
  seq             bigint      NOT NULL CHECK (seq >= 0),
  topic           text        NOT NULL CHECK (topic <> ''),
  event_type      text        NOT NULL CHECK (event_type <> ''),
  payload         jsonb       NOT NULL,
  headers         jsonb       NOT NULL DEFAULT '{}'::jsonb,
  dedup_key       uuid        NOT NULL DEFAULT gen_random_uuid(),
  created_at      timestamptz NOT NULL DEFAULT now(),
  status          text        NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'poison')),
  head            boolean     NOT NULL DEFAULT false,
  attempts        integer     NOT NULL DEFAULT 0 CHECK (attempts >= 0),
  next_attempt_at timestamptz NOT NULL DEFAULT now(),
  last_error      text,
  published_at    timestamptz,
  CONSTRAINT outbox_dedup_key_key UNIQUE (dedup_key),
  CONSTRAINT outbox_key_seq_key UNIQUE (key, seq),
  CONSTRAINT outbox_payload_size CHECK (octet_length(payload::text) <= 262144)
);

-- `head` marks the earliest unpublished row of each key (the insert guard sets it, the promote trigger moves it when a row is
-- published). The relay's poll reads ONLY heads, in (txid, id) order, through this partial index: a claim costs O(batch), whatever the
-- number of keys and however large one key's backlog is (poison rows leave the index through the status predicate).
CREATE INDEX outbox_head_idx ON outbox.outbox (txid, id) WHERE published_at IS NULL AND head AND status = 'pending';
-- at most ONE head per key: two heads would be claimed in one batch and publish a key out of order. A published row leaves this
-- predicate in the same statement that publishes it (guard_update clears its head), before the next row is promoted.
CREATE UNIQUE INDEX outbox_one_head_idx ON outbox.outbox (key) WHERE head AND published_at IS NULL;
-- finds a key's next unpublished row when its head is published, and the key's maximum seq at insert
CREATE INDEX outbox_pending_key_idx ON outbox.outbox (key, seq) WHERE published_at IS NULL;
-- the cleanup's range: oldest published rows first
CREATE INDEX outbox_published_idx ON outbox.outbox (published_at) WHERE published_at IS NOT NULL;

-- High-churn table: every row is inserted, updated once (published_at: a NON-HOT update, because the column is
-- in an index predicate, so each publish writes new entries in the full indexes) and later deleted in batches.
-- Autovacuum must run when ~1% of the table is dead, not 20%, and not be throttled by the global cost delay.
-- TUNABLE starting points; the alert OutboxTableBloat says when they are not enough.
ALTER TABLE outbox.outbox SET (
  autovacuum_vacuum_scale_factor = 0.01,
  autovacuum_vacuum_threshold = 1000,
  autovacuum_vacuum_insert_scale_factor = 0.02,
  autovacuum_analyze_scale_factor = 0.02,
  autovacuum_vacuum_cost_delay = 2
);
