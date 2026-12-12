---
id: change-data-capture
cite: paper:dblog
evidence: moderate
thresholds: derived
decision: how row changes leave the database for other systems, and how a full snapshot and the live change stream are combined without a gap
tools: db-postgres, broker-kafka
related: queue-in-the-database, log-vs-queue-messaging, online-schema-change, idempotency-and-retries, change-stream-bootstrap-and-catch-up, derived-data-and-reprocessing, encoding-and-schema-evolution, event-sourcing-and-cqrs, stream-joins-and-state, htap-replica-for-analytics, replica-apply-capacity-and-lag-ceiling, derived-data-reconciliation-audit, replication-log-format-choice, outbox-relay-delivery-contract, data-contract-ownership-and-quality
---
## When
Preconditions: Another system (search index, cache, warehouse, another service) must follow the rows of a database you own, you need every committed change without losing any, and you can name how long a consumer may lag in seconds and how large the biggest table is. [own: lag budget and table size decide the snapshot method]
Scale: Log-based capture earns its cost once there are more than one downstream consumer or a table too large to re-read on every sync; for one consumer and a small table, an outbox row written with the change is simpler. [own: planning condition, not a source figure] Numeric bar: 2 or more consumers, or a table over 100 GB. [own: two consumers or 100 GB make repeated full reads costly]
## Choose
- Read the database's own commit log (log-based capture) rather than polling a timestamp column or writing from the application twice: it sees every committed change, in commit order, including deletes. [cite: paper:all-aboard-databus] [tools: db-postgres]
- Never write to the database and the downstream system from the application as two separate writes; one of them will fail alone and the two diverge. Write once and derive the other from the log, or use an outbox. [own: a dual write has no atomic commit across two systems]
- Use an outbox row when the event is a business message rather than a mirror of table rows: it is part of the same transaction, and the log reader then ships it. [own: the outbox fits events that are not row mirrors] [tools: db-postgres]
- To seed a new consumer, interleave chunked table reads with the live log, marked by watermark writes so a chunk is reconciled with events of the same key; the stream never pauses and tables are not locked. [cite: paper:dblog]
- Partition the stream by primary key so changes of one row keep their order, and accept no order between keys. [cite: paper:kafka] [tools: broker-kafka]
- Make consumers idempotent and keyed by the row key plus log position, because capture is at least once and a restart replays a tail. [own: restart from a stored position repeats events]
- Evolve a schema in two steps: add the column, let consumers learn it, then use it; version the event payload. [own: producers and consumers deploy at different times]
```ini
# postgresql.conf
wal_level = logical
max_slot_wal_keep_size = 20GB
```
```sql
CREATE ROLE cdc_reader LOGIN REPLICATION;
-- the table owner creates the publication;
-- the reader role needs SELECT for the initial copy
CREATE PUBLICATION app_pub FOR TABLE orders;
SELECT pg_create_logical_replication_slot('app_slot', 'pgoutput');
SELECT slot_name, active,
  pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn) AS retained_bytes
FROM pg_replication_slots;
```
## Avoid
- Polling by an updated-at column as the only capture: it misses deletes and rows committed late with an earlier timestamp. [own: commit order differs from timestamp order]
- Snapshotting by locking the table, or by dumping it and then starting the log at an unrelated moment, which leaves a gap or a duplicate window. [cite: paper:dblog]
- An abandoned replication slot: the database keeps all log files since the slot's position, so the disk fills. Drop unused slots and cap retention. [own: an unconsumed slot retains log without limit unless capped] [tools: db-postgres]
- Treating capture as ordered across keys, or assuming a consumer sees each change once. [own: only per-key order and at-least-once are provided]
## Trade-offs
The db-postgres module does not ship this: it sets no `wal_level` (default `replica`), every application role is NOREPLICATION, and its host rules refuse replication connections. Add `wal_level = logical` (restart), a dedicated role with REPLICATION and a rule that admits it before creating a slot; keep the default slot and sender limits (they also serve standbys). [own: db/conf/pg_hba.conf replication reject rules, postgresql.conf, bootstrap/roles.sql]
Log capture buys completeness, commit order and no write amplification in the application; you pay with an operated reader, a retained log (the slot), and a stream that mirrors your table shape unless you map it. The `max_slot_wal_keep_size` cap trades a protected disk for a consumer that must re-snapshot when it falls behind. Reverse to an outbox table when the downstream needs business events, not row images, or when you cannot enable logical decoding. [own: reverse conditions from the shape of the consumer]

Reversal trigger: Fall back to polling when fewer than 2 consumers read the table and its size is under 100 GB, since replication-slot lag of over 1 GB of retained log then costs more than it saves. [own: 1 GB of retained log held by a slot threatens the primary's disk during a stall; fit the figure to bytes retained during the longest consumer outage seen in a quarter]

## Failure modes
- Retained log growth from a stalled or abandoned slot. Detect with `retained_bytes` per slot and with disk free on the log volume; alert before the cap.
- Consumer falls behind the cap and loses its position. Detect with an invalidated slot state and consumer lag in seconds; re-snapshot.
- Schema change breaks consumers. Detect with consumer decode errors per payload version.
- Slot lost on failover: before Postgres 17 failover slots, a logical slot exists only on the old primary, so a promoted standby leaves a gap. Detect with the slot missing after a failover; re-snapshot.
- A published table without a primary key fails updates and deletes until a replica identity is set. Detect with write errors on that table after publishing; set `REPLICA IDENTITY FULL` or add a key.
- Duplicate or out-of-order application of a replay. Detect with per-key version regressions at the consumer.
## Alternatives
- Log reader producing to a broker, built with broker-kafka: wins when several consumers need the same changes and replay.
- Outbox table in the database, built with db-postgres: wins when events are business messages and one consumer reads them.
- Warehouse-side polling of snapshots: none in tree.
- Transactional outbox overlay of db-postgres: see outbox-relay-delivery-contract for when it wins and what it does not promise.
