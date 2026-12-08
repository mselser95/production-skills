# Outbox: what the application and the consumer must do

The guarantees in [README.md](README.md) hold only if the writer and the consumer keep their half. This file is
that half. `scripts/db-outbox-check.sh` parses the example transaction below (a business write and the outbox
INSERT between BEGIN and COMMIT, no bookkeeping column set), so a change that breaks the contract the example
shows is a red gate, not a stale document.

## The writer

Use the application role (`app_rw`). It can INSERT into `outbox.outbox` and nothing else there: it cannot read,
update or delete an event, and the table forces the bookkeeping columns, so an INSERT cannot create a row that is
already published or pre-poisoned.

```sql
BEGIN;
-- 1. The business change. Taking the aggregate's own row lock HERE is what orders two writers of one key:
--    the second one waits for the first to commit, then reads the next version.
UPDATE app.orders SET status = 'paid', version = version + 1 WHERE id = 42 RETURNING version;
-- 2. The event, in the SAME transaction, on the SAME connection. `seq` is the version returned above; `key` names
--    the aggregate (the order scope: rows of one key are published in seq order); `dedup_key` is the
--    idempotency key the consumer will see.
INSERT INTO outbox.outbox (key, seq, topic, event_type, payload, dedup_key)
VALUES ('order:42', 7, 'orders', 'order.paid', '{"order_id": 42, "total": "19.90"}', '6c1d1b0e-2f4a-4a53-9a0e-0d7e3f6b9a11');
COMMIT;
```

Rules, each one a failure someone has had:

- **Same transaction, same connection.** Commit the business change and then publish, and a crash between the two
  loses the event; publish and then commit, and a rollback publishes an event for something that never happened.
  A trigger that swallows the error, or a second connection, brings the dual write back. The live test kills a writer
  between the two statements and a failing outbox INSERT must roll the business row back too.
- **The table enforces it: an INSERT whose `seq` is not above the key's current maximum is refused** (`check_violation`, the
  whole transaction rolls back), and inserts of one key are serialised by an advisory lock until commit. The rule below is
  still how you get a correct `seq`.
- **`seq` is per key and assigned while you hold the aggregate's row lock** (a `version` column on the aggregate is
  the usual source). `UNIQUE (key, seq)` rejects a reused value. Without the lock two concurrent writers of one key can
  take their `seq` in one order and commit in the other; the relay still publishes by `seq`, but the later writer's
  transaction can have committed first, and a consumer that needs the business order gets it only if `seq` is the
  business order. Gaps in `seq` are fine (the relay only compares), ties are not.
- **`dedup_key` comes from the caller when the request can be retried** (the request id): a retried request then hits
  the unique constraint, the transaction fails as a whole, and the first attempt's rows stand. Leave it out and the
  table generates a random one, which makes the event unique but not idempotent against a client retry.
- **Payload is JSON, capped at 262144 bytes of text** (a CHECK). Put a reference to a large object, not the object.
  Money and ids as strings; the relay forwards the payload text exactly as stored, it does not reformat numbers.
- **Never read the table from the application, never UPDATE or DELETE.** Replaying or discarding is an operator job
  (see [observability/RUNBOOK.md](observability/RUNBOOK.md)).
- **Do not hold the transaction open across slow calls.** An open transaction stalls publishing of every row newer than
  it (the relay's horizon rule, explained in the README) and holds back vacuum.
- A pooler in transaction mode is fine for the writer; the relay is the one that needs a session.

## The consumer

Delivery is at least once: a relay killed after the sink took a message and before it marked the row sends it again,
and the sink's own retries repeat it. **The consumer must be idempotent on `dedup_key`** (the message id the relay
passes to the sink). The robust shape is an inbox table in the consumer's own database, written in the SAME transaction
as the effect:

```sql
CREATE TABLE inbox (dedup_key uuid PRIMARY KEY, processed_at timestamptz NOT NULL DEFAULT now());
-- per message, in one transaction with the effect:
--   INSERT INTO inbox (dedup_key) VALUES ($1) ON CONFLICT DO NOTHING;   -- 0 rows inserted = already done: acknowledge and skip
```

Keep inbox rows at least as long as the longest period in which a duplicate can still arrive: the relay's retry
horizon (`--max-attempts` with its backoff) plus the outbox retention plus any replay you allow. A broker's own
deduplication window helps with quick producer retries; it is not a substitute for the inbox
(see the decision card `idempotency-and-retries` of the prod-architect skill).

Order: events of one `key` arrive in `seq` order from one relay; after a redelivery a consumer can see seq N again
after N+1. A consumer that needs strict per-key order keeps the last applied `seq` per key and ignores anything not
newer (this also covers the duplicate). There is no order between keys.

What a consumer may assume: at-least-once delivery, the same `dedup_key` on every copy, `seq` order within a key after
de-duplication by last-applied `seq`. What it must NOT assume: any order between keys, ids or `txid`s increasing in the order
messages arrive, or a gap-free `seq`. In particular it must keep **no high-water mark** on `txid` or `id`: the relay publishes
one row per key per batch, so a row with a lower `txid` can arrive after one with a higher one, and a mark would drop it.

## Running it

```
# migrations, once and on every release (the runner is idempotent and refuses an edited applied file)
python3 -I -B db/py/migrate.py --stream outbox --dir db/outbox/migrations --psql-argv-json '["psql", "-X", "-q", "-At", "service=migrator"]'

# the relay (one or several; keep --retention-seconds longer than your replay and dedup windows)
python3 -I -B db/outbox/relay/relay.py --psql-argv-json '["psql", "-X", "-q", "-At", "service=relay"]' \
    --sink plugin:/opt/sinks/broker.py:Sink --retention-seconds <seconds> --metrics-file /var/lib/node-exporter/textfile/outbox.prom
```

`service=relay` is a libpq service name (a `pg_service.conf` entry holding host, user, TLS mode and a password file);
the password never goes on the command line. A sink is any class with `publish(msg)` that returns only when the broker
has the message and raises on anything else; a file sink and a stdout sink ship with the relay. Pass `msg["dedup_key"]`
as the broker's message id.

Sizing the relay: `--batch` bounds both the rows locked and the time the transaction stays open
(`--max-batch-seconds`); a slow sink therefore costs lag, not locks. One event per key is published per batch.
