---
id: online-schema-change
cite: paper:online-asynchronous-schema-change-f1
evidence: strong
thresholds: derived
decision: how to change a live table's schema with no downtime and no incompatible writers
tools: db-postgres
related: index-and-access-path-choice, durability-and-recovery, api-versioning-and-compatibility, change-data-capture, data-model-choice, encoding-and-schema-evolution, multi-tenancy-data-isolation, schema-change-snapshot-versions, long-read-snapshot-and-vacuum-horizon
---
## When
Preconditions: Several application versions run at once during a rollout, and the table is too large or hot for a blocking change; you know the largest lock wait your service tolerates. [own: rolling deploys mean old and new code coexist]
Scale: A backfill should cap its batch so each transaction holds locks for well under a second and replication lag stays within its budget. [own: planning rule tied to lag and latency budgets] Numeric bar: batch locks under 100 ms. [own: a tenth of a second of lock is below request timeouts]
## Choose
- Split a change into compatible steps; the F1 paper's intermediate states (delete-only, then write-only, before fully public) are what keep adjacent versions safe. In practice: expand (add the new structure), backfill, switch, contract (drop the old). [cite: paper:online-asynchronous-schema-change-f1] [own: the expand and contract naming is ours] [tools: db-postgres]
- Make any two adjacent schema states mutually compatible, because servers running the old and the new state touch the same rows at once. [cite: paper:online-asynchronous-schema-change-f1]
- Add a column as nullable; since Postgres 11 a constant default is metadata only and only a volatile default rewrites the table, though the ALTER still takes a brief ACCESS EXCLUSIVE lock (hence lock_timeout). Build indexes with CONCURRENTLY, which needs a non-transactional migration. [own: documented Postgres behaviour since version eleven] [tools: db-postgres]
- Set lock_timeout on every migration so it fails fast instead of queuing behind a long transaction and blocking everyone behind it. [own: a waiting DDL blocks later queries] [tools: db-postgres]
- Backfill in small keyed batches with pauses, watching replica lag and lock waits, and make each batch idempotent. Add the NOT NULL check NOT VALID before the backfill and VALIDATE it only after. [own: throttling keeps the primary healthy] [tools: db-postgres]
```sql
SET lock_timeout = '2s';
ALTER TABLE accounts ADD COLUMN tier text;
ALTER TABLE accounts ADD CONSTRAINT tier_set CHECK (tier IS NOT NULL) NOT VALID;
UPDATE accounts SET tier = 'basic' WHERE id BETWEEN $1 AND $2 AND tier IS NULL; -- per batch
ALTER TABLE accounts VALIDATE CONSTRAINT tier_set;
ALTER TABLE accounts ALTER COLUMN tier SET NOT NULL;
ALTER TABLE accounts DROP CONSTRAINT tier_set;
CREATE INDEX CONCURRENTLY accounts_tier ON accounts (tier);
```
## Avoid
- A rename or type change in one step; old code breaks. Add a new column and migrate instead. [own: renames are not compatible with the previous version]
- Dropping a column in the same release that stops using it. [own: rollback needs the column still present]
- One giant UPDATE for the backfill; it holds locks, bloats the table and floods replication. [own: a single transaction scales cost with table size]
- Migrations that wait for a lock without a timeout. [own: unbounded waits become an outage]
## Trade-offs
Zero downtime costs several releases per change, temporary dual writes and extra storage. A blocking change is simpler and acceptable for a small table in a maintenance window.
Reverse when the table is tiny and a window is acceptable; do the one-step change. [own: complexity must be earned by table size]

Reversal trigger: Cap each backfill batch so locks last under 100 ms and lag stays under 5 s; switch to a shadow-table copy when a table exceeds 100 GB. [own: 100 ms of lock is below a request timeout's noticeable stall]

## Failure modes
- Migration stuck behind a long transaction. Detect with blocked sessions in pg_stat_activity and a migration timeout alert.
- Failed concurrent index build leaves an invalid index. Detect with indisvalid false in pg_index.
- Replica lag during backfill. Detect with replication lag seconds and pause the loop above the budget.
- Old code writing rows the new state forbids. Detect with constraint violation errors during rollout.
## Alternatives
- Maintenance window with a blocking change, built with db-postgres: wins when the table is small and downtime is allowed.
- Shadow table and cutover, built with db-postgres: wins when a rewrite of the whole table is unavoidable.
- Schemaless documents, built with db-mongo: wins when readers tolerate missing fields.
