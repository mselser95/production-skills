---
id: queue-in-the-database
cite: paper:queues-databases
evidence: moderate
thresholds: derived
decision: whether to use a table in the primary database as the queue or outbox before adding a broker
tools: db-postgres, queue-postgres-jobs
related: log-vs-queue-messaging, stream-processing-semantics, change-data-capture, deadlock-avoidance-and-lock-ordering, poison-message-and-dead-letter-policy, job-queue-priority-lanes-and-leases, delayed-and-scheduled-delivery, outbox-relay-delivery-contract, durable-stream-consumer-groups-vs-broker
---
## When
Preconditions: The work item must commit atomically with a business write, volume is known, and the team does not yet run a broker. [own: atomicity with the write is the deciding property]
Scale: A table queue is a sound first choice below roughly 1000 jobs per second; beyond that, measure lock contention and table bloat before staying. [own: planning heuristic, depends on hardware]
## Choose
- Write the job row in the same transaction as the business change (transactional outbox), so the job is enqueued with the state change. [cite: paper:queues-databases] [tools: db-postgres]
- Let a relay publish the committed rows later (the outbox pattern). [own: the relay is our pattern, not argued by the cited paper] [tools: db-postgres]
- Claim rows with a skip-locked style select and a lease column (claimed_until), commit the claim, run the work, then mark done; a reaper reclaims expired leases. When the effect is inside the same database, mark done in the same transaction instead. [own: standard practice for competing consumers on one table] [tools: db-postgres, queue-postgres-jobs]
- Add a partial index on unpublished rows so the claim stays cheap as the table grows. [own: keeps the claim scan small] [tools: db-postgres]
- Keep per-key order across several relays by claiming a row only when no earlier unpublished row of its key exists, and read only rows whose inserting transaction is older than every open one, because ids are handed out at insert and not at commit. [own: a later id can commit first, and a cursor on id then skips the earlier row for good] [tools: db-postgres]
- Give every message a stable id and make handlers idempotent, because the relay and workers can repeat. [cite: paper:idempotence-not-medical-condition]
- Keep entities that must change together inside one scope of atomicity and talk to other scopes by messages. [cite: paper:life-beyond-distributed-transactions]
```sql
CREATE INDEX outbox_unpublished ON outbox (id) WHERE published_at IS NULL;
UPDATE outbox SET claimed_until = now() + interval '30 s'
WHERE id IN (SELECT id FROM outbox
  WHERE published_at IS NULL AND (claimed_until IS NULL OR claimed_until < now())
  ORDER BY id LIMIT 100 FOR UPDATE SKIP LOCKED)
RETURNING id, payload;
```
## Avoid
- A two-phase commit across the database and a broker; use the outbox instead. [cite: paper:life-beyond-distributed-transactions]
- Several relays with plain skip-locked claims, except when per-key order is not required or the claim carries the per-key test above, since they lose it. [own: parallel claimers interleave rows of one key]
- Never-pruned queue tables, which bloat and slow every claim. [own: dead rows degrade index scans badly]
- Long transactions holding claimed rows during slow external calls. [own: locks and vacuum pressure both grow]
## Trade-offs
Reverse to a broker when claim contention or bloat shows in the oldest-age metric, or consumers outside the database need replay. [own: signals that the ceiling is reached]
You gain atomicity and no new infrastructure; you pay with database load, polling latency and a ceiling on throughput. The queue shares failure with the primary.

Reversal trigger: Move to a broker when the queue exceeds 1000 jobs per second or consumers poll with over 10% of database CPU. [own: 1000 jobs per second is a typical table queue ceiling]

## Failure modes
- Table growth and bloat. Detect with row count and dead tuples on the queue table.
- Stuck rows from crashed workers. Detect with oldest unclaimed or in-flight age.
- A long transaction pins the oldest visible row version and bloats the queue table. Detect with the oldest transaction age in pg_stat_activity.
- Duplicate effects from relay retries. Detect with duplicate id counts at the consumer.
## Alternatives
- Broker log, built with broker-kafka: wins when throughput or fan-out outgrows one database.
- Managed queue, built with broker-sqs: wins when workers are independent of the database.
- Table queue (chosen), built with db-postgres: wins while atomicity with business writes matters most.
- Transactional outbox overlay of db-postgres: see outbox-relay-delivery-contract for when it wins and what it does not promise.
- Stream with consumer groups on the cache engine's persistent overlay, built with cache-redis (`redis/streams`): wins when the backlog fits in memory, a cache engine already runs and handlers are idempotent; see durable-stream-consumer-groups-vs-broker.
