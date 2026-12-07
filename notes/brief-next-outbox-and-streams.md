# Brief: Postgres transactional outbox + Valkey/Redis Streams as a queue (part 2)
Recon of origin/master of production-skills, 2026-12-07. Read-only; no builds, no containers, no test runs.

## 1. What exists today and the gap
- db-postgres (prod-new/modules/db-postgres, unit `db`, kind database, lang sql): PostgreSQL 18 pinned (pair with Timescale), `db/bootstrap/roles.sql`
  creates roles `app_owner`, `app_migrator`, `app_rw`, `app_ro`, `app_monitor`, schema `app` with default privileges (rw: S/I/U/D on tables; ro: S),
  `pg_hba.conf` scram + TLS only, postgresql.conf hardened, exporter overlay + 5-ish alerts + promtool tests, gates `db-pin-check.sh`, `db-ci-wired.sh`,
  `db-scrape-test.sh`, selftests with mutations, live `db-bootstrap-test.sh`. GAPS for an outbox: NO migrations directory or runner (db-mongo,
  cassandra, mysql siblings have one plus CLIENT.md; db-postgres has neither), no CLIENT.md, no relay role, `wal_level` not declared logical (not verified:
  grep postgresql.conf), no replication/slot alerts, no per-table bloat alert (outbox is a high-churn table).
- Brokers: broker-kafka (topics.yaml + topics.lock, schemas buf, DLQ conventions not verified), broker-nats (JetStream streams/consumers as JSON, DLQ
  stream, `sync_interval: always` after the Jepsen 2025-12-08 finding, README says "outbox relays" must go to a stream with explicit ack), broker-sqs.
  There is NO Redis Streams queue anywhere. cache-redis is explicitly a cache: `allkeys-lfu` + `appendonly no` + `save ""`; the README states that mixing
  durable data with an `allkeys-*` policy is a design error, and ships `compose.durable.yml` (AOF + noeviction) opt-in. The app ACL there grants no
  XADD/XREADGROUP family (not verified which command categories; check `users.acl.example`).
- Cards already deciding: `queue-in-the-database` (table queue/outbox below ~1000 jobs/s, same-transaction write; tool db-postgres),
  `change-data-capture` (log-based vs polling vs double write; tools db-postgres, broker-kafka), `log-vs-queue-messaging` (log vs queue vs pub/sub),
  `idempotency-and-retries` (assume at-least-once; dedup window), `exactly-once-read-process-write`, `cross-service-transactions`,
  `change-stream-bootstrap-and-catch-up`, `backpressure-and-overload`, `queue-delay-target-and-drop-policy`, `fencing-tokens-and-exclusive-ownership`,
  `durable-workflow-execution`, `stream-processing-semantics`, `crash-only-design`.
- Notes: `notes/brief-module-db.md` (house rules: check PARSES not greps; one settings table for hermetic and live; forward-only migrations with ledger;
  least-privilege roles; every rule has a selftest mutation), `notes/research/cache-redis.md`.
GAPS: (a) no outbox template (table, writer helper contract, relay, cleanup, metrics); (b) no Streams queue and no ACL/persistence profile for one;
(c) cards decide "outbox or CDC" but nothing a service can copy; (d) db-postgres lacks the migrations layer an outbox must live in.

## 2. Deliverable shape (recommendation)
OUTBOX: a new module `pattern-outbox-postgres` (requires db-postgres; one broker chosen by a slot, default NATS JetStream or Kafka sink adapter
interface), NOT a patch to db-postgres: db-postgres stays "image pin + hardened baseline" and the outbox is an app-layer contract that many services copy.
Prerequisite slice (small, in db-postgres): a `db/migrations/` layout + forward-only runner + `CLIENT.md`, because the outbox DDL has to live in one.
STREAMS: a new module `broker-valkey-streams` (kind broker, language `valkey`, naming like broker-*), separate from `cache-redis`, because the profile
is the opposite (AOF, noeviction, replication, an XAUTOCLAIM janitor). Reuse cache-redis' TLS/ACL bootstrap by copying the hardened shape, not by
sharing files (modules are self-contained in the assembler). Alternative rejected: add streams to cache-redis (breaks its eviction/persistence invariants;
the README forbids that mix).
Each ships check + selftest (mutation per rule) + a live lane; the hermetic gate PARSES SQL and conf, and runs a reference relay against an in-memory
model with fault injection.

## 3. File trees (proposed)
```
prod-new/modules/pattern-outbox-postgres/module.json   (requires: db-postgres)
  outbox/README.md CLIENT.md
  outbox/migrations/0001_outbox.sql 0002_outbox_relay_role.sql 0003_outbox_partitions.sql
  outbox/relay/CONTRACT.md  relay/ref/py/{relay.py,model.py}      # polling relay reference, stdlib + a fake DB model
  outbox/consumer/IDEMPOTENT-CONSUMER.md  consumer/inbox.sql      # dedup (processed_messages) table
  outbox/cdc/README.md  cdc/publication.sql  cdc/slot-policy.md   # logical decoding variant, off by default
  outbox/observability/{required-metrics.txt,alerts/outbox.rules.yml,alerts/outbox.rules.test.yml,RUNBOOK.md}
  scripts/outbox-check.sh  scripts/tests/outbox-selftest.sh  scripts/outbox-live.sh
prod-new/modules/broker-valkey-streams/module.json
  streams/{README.md,CLIENT.md,compose.yml,compose.observability.yml,image.lock}
  streams/conf/valkey-streams.conf  conf/expected-config.txt  conf/users.acl.example
  streams/streams/streams.yaml streams.lock              # stream, groups, maxlen/minid, DLQ stream, min-idle, max-deliveries
  streams/janitor/CONTRACT.md  janitor/ref/py/janitor.py   # XAUTOCLAIM + DLQ reference over a model
  streams/observability/{required-metrics.txt,alerts/*,RUNBOOK.md}
  scripts/streams-check.sh scripts/tests/streams-selftest.sh scripts/streams-live.sh
```

## 4. OUTBOX: contract, failure modes, gate, mutation
Table (app schema): `outbox(id bigint identity, aggregate_type text, aggregate_id text, seq bigint, event_type text, payload jsonb,
headers jsonb, dedup_key uuid NOT NULL UNIQUE, created_at timestamptz default now(), published_at timestamptz NULL, attempts int default 0,
last_error text, status text check in ('pending','sent','poison'))`, partial index `ON outbox (id) WHERE published_at IS NULL`,
unique `(aggregate_type, aggregate_id, seq)`. Payload size cap (check constraint) because NOTIFY carries < 8000 bytes and brokers have caps.
R1 Write in the SAME transaction as the state change (single INSERT after the business writes; same connection; never from a trigger that
   swallows errors). Failure: dual write (commit then publish) loses events. Gate: SQL parser asserts the client-contract example transaction
   contains both statements between BEGIN/COMMIT; live: kill between statements -> neither row exists. Mutation: example moved out of the txn -> red.
R2 Relay = polling, claim with `SELECT ... WHERE published_at IS NULL ORDER BY id LIMIT n FOR UPDATE SKIP LOCKED` inside a transaction that also
   marks sent after the broker acks (PG docs: SKIP LOCKED is for queue-like tables; it gives an inconsistent view, fine here). Failure: two relays
   take the same row (without SKIP LOCKED they serialise; with a plain SELECT they duplicate). Ordering caveat (important): SKIP LOCKED + several
   relays can publish id 7 before id 5 for the same aggregate. Contract options: (a) one relay per partition key range (hash(aggregate_id) mod N,
   each relay owns a shard via advisory lock), (b) a single relay (simple, <~1000 ev/s per the card), (c) per-aggregate head-of-line check
   `NOT EXISTS earlier unsent row for the same aggregate`. Recommend (a)/(b); contract states ordering is per aggregate only, never global.
   Gate: reference relay + model DB with N relays and fault injection (crash after publish before mark; crash before publish; broker timeout);
   invariant: every row published at least once, per-aggregate order preserved at the sink, duplicates allowed. Mutations: drop SKIP LOCKED (model
   serialises -> liveness vector red), mark-before-publish (loss vector red), unordered claim (order vector red).
R3 Delivery = at least once; consumers dedupe on `dedup_key` (also the broker message id: NATS `Nats-Msg-Id` dedup window, Kafka key + consumer
   inbox). Inbox table `processed_messages(dedup_key PRIMARY KEY, processed_at)` written in the SAME transaction as the consumer's effect;
   conflict = already done, ack. Dedup window >= longest retry horizon (card idempotency-and-retries). Mutation: inbox insert outside the effect
   txn -> double-effect vector red.
R4 Poison rows: `attempts` bound (e.g. 10) with exponential backoff and `next_attempt_at`; after the bound status `poison`, relay skips, alert fires,
   a documented manual requeue statement. Never block the head of the queue behind one bad row (unless ordering for that aggregate demands it:
   then the aggregate parks, others continue). Mutation: remove the bound -> relay spins vector red.
R5 Cleanup: delete or archive sent rows older than retention. Row-by-row DELETE bloats; prefer time-partitioned table (`PARTITION BY RANGE (created_at)`,
   drop whole partitions) once > ~1M rows/day (planning heuristic; measure). Autovacuum tuning for the non-partitioned form
   (`autovacuum_vacuum_scale_factor` low per table). Relay must not delete rows still pending. Gate: parser asserts partition DDL has a drop job doc and a
   default partition; live: partition drop leaves pending rows in newer partitions. Mutation: retention shorter than the dedup window -> check red.
R6 Roles: the app writes with `app_rw` (already INSERT-capable); the relay uses a separate `app_outbox_relay` with SELECT/UPDATE (and DELETE only if
   non-partitioned) on `app.outbox` only, no access to business tables; the exporter user reads stats. Gate: parse roles/migrations: relay role has
   no grant on other tables; `app_rw` has no UPDATE on outbox published_at. Mutation: grant ALL on schema to relay -> red.
R7 Metrics and alerts (house rule: required-metrics + rules + promtool test with firing and non-firing case per alert):
   `outbox_oldest_unsent_age_seconds` (the key one, paging when > the SLO), `outbox_pending_rows`, `outbox_poison_rows`, `outbox_relay_publish_errors_total`,
   `outbox_relay_up`. Source: a relay-exposed endpoint or a SQL exporter query on the monitor role (state which; exporter allowlist is closed, so the
   allowlist changes). Mutation: delete an alert test case -> parity red.
R8 Alternative relays. LISTEN/NOTIFY is a WAKE-UP hint only: not persistent, listener must be on a session connection (not transaction pooling),
   payload < 8000 bytes, delivered at commit, queue ~8 GB and a stuck listener makes commits fail; so the relay still polls on a timer. Logical
   decoding/CDC (publication on the outbox table, pgoutput, a slot, Debezium-style or a small consumer): lowest latency, no polling load, commit order,
   BUT an unconsumed slot retains WAL and can fill the disk; requires `wal_level=logical`, `max_replication_slots`, `max_slot_wal_keep_size` set
   (slot invalidates instead of filling disk, then the consumer must resync), failover-slot setup (PG 17+ `failover` slots) and slot-lag alerts. Slot position
   is persisted at checkpoint so duplicates after a crash are possible (the consumer dedupes by LSN/dedup_key). Recommend polling first (card
   queue-in-the-database: below ~1000 jobs/s), CDC as a documented upgrade with its own gate set: conf parity (`wal_level`, `max_slot_wal_keep_size` not -1),
   alert on `pg_replication_slots` retained bytes. `pg_logical_emit_message` is an option for a table-less outbox (general knowledge, not verified here).
R9 Idempotent write path of the producer itself: `dedup_key` supplied by the caller (request id) so a retried HTTP request does not create two events (unique violation = success).

## 5. VALKEY STREAMS as a queue: contract, failure modes, gate, mutation
Facts (Valkey streams-intro, fetched): consumer groups give each entry to one consumer; `XREADGROUP >` new, numeric id re-reads own pending history; entries
stay in the pending entries list until `XACK`; `XPENDING` extended form shows idle time and delivery count; `XAUTOCLAIM` (6.2+) takes over entries idle
> min-idle-time and returns a cursor (`0-0` = end); delivery counter increments on XCLAIM or pending-history read; docs advise moving high-count
entries to another stream and alerting; `XTRIM MAXLEN` (`~` approximate is cheaper) and `MINID`; a stream may trim to zero and keep its groups;
replication is asynchronous so XADD/group state can be lost on failover; `WAIT` reduces, not removes; AOF with strong fsync for durability; `XDEL` frees
memory only when a whole node empties. (XACKDEL/XDELEX exist in the 8.x/9.x command list; semantics NOT read.)
S1 Profile: dedicated instance(s); `appendonly yes`, `appendfsync everysec` (loss window up to ~1 s) or `always` (measured cost) as an explicit choice
   recorded in `expected-config.txt`; `maxmemory-policy noeviction` (a full queue must refuse writes, not drop messages); `maxmemory` sized for max backlog
   (MAXLEN x avg entry); `min-replicas-to-write 1` + `min-replicas-max-lag` only if replicas exist; TLS-only + ACL (copy cache-redis). Gate: conf parity as
   cache-check does (parse, declared == conf). Mutations: `allkeys-lfu` or `appendonly no` -> red (the exact failure that silently deletes the queue).
S2 ACL: producer `+xadd` on `~stream:orders:*` only; consumer `+xreadgroup +xack +xautoclaim +xpending +xclaim`; janitor adds `+xadd` to the DLQ and
   `+xtrim`; no `+@dangerous`, no `FLUSHALL`, no `DEL` on streams for consumers. Gate: ACL parse per user with rule-order check (reuse cache-check technique);
   live NOPERM matrix. Mutation: consumer gets `+@all` -> red.
S3 Entry shape: `{v: schema version, id: dedup key, type, payload (size capped), trace}`; consumers idempotent (at-least-once: a crash after effect before XACK
   redelivers). Keep an inbox/dedup in the consumer's own store; the stream id is not a business key.
S4 Stuck entries: janitor loop `XAUTOCLAIM stream group janitor <min-idle> 0-0 COUNT n`; min-idle > p99 processing time x 3; entries with delivery count >
   max-deliveries are XADDed to `<stream>:dlq` with the original id and reason, then XACKed; DLQ has its own retention and an alert. Failure modes: min-idle
   too low causes duplicate processing of slow jobs (pair with idempotency); janitor not running (alert on oldest pending idle); consumer name churn on
   pod restarts leaves ghost consumers (delete idle consumers with `XGROUP DELCONSUMER` after claiming their pending). Gate: reference janitor against a
   model of the PEL with a fake clock: a stuck entry is claimed once min-idle elapses, delivery count increments, entry reaches DLQ after N, nothing
   acked twice. Mutations: janitor acks before DLQ write (loss vector red), min-idle 0 (duplicate storm vector red), no DLQ bound (infinite redelivery red).
S5 Trimming: `XADD ... MAXLEN ~ N` or `MINID ~ <now - retention>`; trim must NOT delete entries still in a group's PEL or beyond the slowest group's last-delivered id
   (trimming ahead of a lagging group loses messages silently; XTRIM does not check groups). Contract: trim by MINID computed from min(last-delivered-id of all groups)
   and a retention floor, never MAXLEN alone on a work stream. Mutation: janitor trims by MAXLEN smaller than backlog -> loss vector red.
S6 Metrics/alerts: stream length, oldest pending idle, pending count per group, consumers per group, lag (entries-read / lag fields of XINFO GROUPS in recent
   versions: NOT verified for Valkey), DLQ length, memory vs maxmemory, AOF rewrite/fsync delays, replication offset lag. redis_exporter exposes stream metrics only
   with `check-streams`-style flags (NOT verified; exporter allowlist is closed so the flag set changes). Alert: PendingOldestIdle > SLO, DlqNotEmpty, StreamMemoryNearMax,
   NoConsumers (group has pending but zero active consumers). Each with promtool firing and non-firing cases.
S7 When NOT to use (README must say, and card must say): need replay for many independent consumers over days (use Kafka), cross-region durability, a loss
   window of 0 (async replication loses acknowledged XADDs on failover), backlog larger than RAM (streams live in memory; SQS/Kafka/JetStream on disk), strict
   per-key ordering across many consumers (a group has no partitions: ordering needs one consumer per key shard = several streams), exactly-once (not offered),
   atomic with a Postgres write (use the outbox: write to PG, relay into the stream). Use it for: low-latency work queues, short backlogs, where Valkey is already
   run, loss window of ~1 s is accepted. Compare with NATS JetStream in this repo (disk-backed, `sync_interval: always`, replicas 3).

## 6. Needs a container or live lane
- Outbox: real Postgres for SKIP LOCKED with 2+ concurrent claimers, kill-the-relay between publish and mark, partition drop, NOTIFY wake-ups, logical slot lag; extends
  db-postgres' `db-bootstrap-test.sh` style (throwaway project). Broker sink: NATS or Kafka container for the end-to-end (E2E rule in memory: probe the effect).
- Streams: real Valkey with AOF for restart-recovery, `kill -9` loss window with `everysec`, XAUTOCLAIM under a stuck consumer, replica failover loss (needs 2 containers),
  scrape vs `required-metrics.txt`. All manual lanes; host disk floor means not run during recon; AOF tests need a volume.

## 7. Cards to add or link
Link: queue-in-the-database, change-data-capture, log-vs-queue-messaging, idempotency-and-retries, exactly-once-read-process-write, queue-delay-target-and-drop-policy,
backpressure-and-overload, cache-aside-and-invalidation (delete-after-commit via outbox). Add: `transactional-outbox-relay` (polling vs CDC thresholds, ordering shards, poison,
cleanup; tools db-postgres + broker-*), `inbox-and-consumer-dedup` (or fold into idempotency card as an extension), `streams-as-work-queue` (when Valkey Streams vs JetStream/SQS/Kafka;
loss window numbers marked `[own:]`), `replication-slot-wal-retention` (CDC operations risk). Existing card `queue-in-the-database` gets a pointer to the template.

## 8. Implementer task slices (each <= ~40 calls, disjoint files, Sonnet)
 O0 db-postgres prerequisite: `db/migrations/` + runner + `db/CLIENT.md` (own files; confirm `wal_level` setting; no outbox yet).
 O1 outbox DDL + roles migration + SQL parser check (`outbox/migrations/*`, `scripts/outbox_sql_check.py`).
 O2 relay contract + reference relay + fault-injection model + vectors (`outbox/relay/*`, `scripts/outbox-model-test.py`).
 O3 consumer inbox contract + `inbox.sql` + vectors.
 O4 observability for the outbox (required-metrics, rules, tests, RUNBOOK) + exporter-allowlist change coordinated with db-postgres owner.
 O5 CDC variant docs + `publication.sql` + slot policy + conf-parity rules (off-by-default) + alerts on slot retained bytes.
 O6 outbox-check.sh + selftest mutations (runs after O1-O5) + `outbox-live.sh`.
 S1 broker-valkey-streams conf + compose + image.lock (reuse the pinned Valkey digest; do not re-pin) + expected-config + `streams-check.sh` conf/ACL sections.
 S2 `streams.yaml` + lock + janitor contract + reference janitor/model + vectors.
 S3 observability (metrics, alerts, runbook) + exporter flags (verify live first).
 S4 selftest mutations + `streams-live.sh`.
 S5 CLIENT.md, README ("when not to use"), cards. Review: prod-validator per slice; mutations re-run by the validator.

## 9. Open questions for the owner
 Q1 Default sink for the outbox template: NATS JetStream, Kafka, or SQS (module slot)? Which does the first adopter use?
 Q2 Ordering requirement: per aggregate only (proposed), or global? Global forces a single relay.
 Q3 Is a ~1 s loss window (AOF everysec, async replicas) acceptable for Streams, or must the default be `appendfsync always`?
 Q4 Should O0 (migrations layer in db-postgres) be done first, or should the outbox ship its own mini runner like siblings?
 Q5 Is CDC (logical slot) in scope now or documented only? It adds WAL-retention operational risk.
 Q6 Naming: `broker-valkey-streams` vs `broker-redis-streams` (cache-redis keeps `redis` in the id for ecosystem reasons).
 Q7 Relay language: reference in Python for gates, but which language does the production relay run in per service?

## 10. Sources (fetched 2026-12-07) and NOT verified
- https://valkey.io/topics/streams-intro/ (groups, pending list, XPENDING, XAUTOCLAIM 6.2, delivery counter, XTRIM MAXLEN/MINID, async replication loss, WAIT, XDEL memory).
- https://www.postgresql.org/docs/current/sql-select.html (locking clause: SKIP LOCKED for queue-like tables, inconsistent view, row-level only).
- https://www.postgresql.org/docs/current/sql-notify.html (payload < 8000 bytes, ~8 GB queue, delivery at commit, dedup within a txn, commit order; page shows PG 19 docs; pooler caveat is the
  fetch tool's inference, not a doc statement).
- https://www.postgresql.org/docs/current/logicaldecoding-explanation.html (slots, WAL retention, slot position persisted at checkpoint, failover slot requirements; commit order,
  `pg_logical_emit_message` and `max_slot_wal_keep_size` are NOT on that page: background knowledge).
- https://valkey.io/blog/ (9.2 2026-11-19 etc.), https://valkey.io/topics/migration/, https://redis.io/blog/agplv3/ (as in the cache brief).
- Repo: broker-nats README (Jepsen NATS 2.12.1, 2025-12-08, `sync_interval: always`; link not re-fetched), db-postgres README and roles.sql, the cards named in section 1.
NOT VERIFIED: XACKDEL/XDELEX semantics and whether Valkey 9.2 ships them; exporter stream metrics/flags and names; `XINFO GROUPS` lag field in Valkey; Valkey `WAIT`/`min-replicas` behaviour with
streams under failover; current `users.acl.example` command categories; db-postgres `wal_level`; Kafka/SQS DLQ conventions in this repo; Debezium or other CDC tool versions; the 1000 jobs/s and 1M rows/day
thresholds (heuristics, the card marks its figure `[own:]`); PG 18 specifics beyond failover slots (PG 17+ is background knowledge). Nothing here was built or run.
