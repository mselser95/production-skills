# MongoDB (secondary engine)

Same procedure as `SKILL.md`: evidence, one primary cause, cheapest fix, proof. Do not transplant PostgreSQL advice: planner, locks and statistics differ.
Depth, loaded on demand and each claim marked `seen:` where the pinned server produced it: `mongo-playbooks.md` (plans, indexes, pipelines), `mongo-schema-writes.md` (document shape, time series, validation, consistency,
upsert races), `mongo-ops.md` (profiler, `$currentOp`, `$indexStats`, sizes, roles, what was not run).

## What the module ships (db-mongo)

MongoDB 8.0, image pin 8.0.34, as a single-node replica set for dev and CI (keyFile, TLS only, SCRAM-SHA-256, no published port). Roles `app`, `readonly`, `migrator`, `monitor`, `backup`, `root`.
Database `app`, collection `items` with a strict `$jsonSchema` validator and indexes declared in files and created by `migrations/0001_items.js`. An explain gate (`mongo/gates/explain-check.js`)
reads `mongo/queries/items.json` and FAILS on a COLLSCAN, an in-memory SORT, an examined-to-returned ratio over the file's limit (10), or a declared index no listed query uses. It does not gate time. No sharding, no production topology: a topology question is a gap row for the template owners.
Server-side deadline: `defaultMaxTimeMS` 30000 for reads through a cluster parameter; it aborts only with authorization on, and only for users without `bypassDefaultMaxTimeMS` (`mongo-ops.md`).

## Evidence

- Plan: `db.coll.find(<filter>).sort(<s>).limit(n).explain("executionStats")`; aggregations: `db.coll.explain("executionStats").aggregate([...])`. Use real filter values; a skewed column needs the common AND the rare value.
- Indexes: `db.coll.getIndexes()`; usage: `db.coll.aggregate([{ $indexStats: {} }])` (explain does not count, a lost plan trial does not count, counters reset on restart: `mongo-ops.md`).
- Sizes and counts: `db.coll.aggregate([{ $collStats: { storageStats: {} } }])` (on a time-series collection `db.coll.stats()` has no `count`); server version `db.version()`.
- Slow operations: `operationProfiling.mode: slowOp`, `slowOpThresholdMs: 100` (`mongo/conf/mongod.conf`): operations over 100 ms go to `system.profile` (capped, 1 MB by default) and the server log.
  Per database: `db.getSiblingDB("app").system.profile.find().sort({ ts: -1 })`. Seen on an authenticated 8.0.34 set: `clusterMonitor` (the `monitor` role) reads `system.profile`; `read` and `readWrite` do not (Unauthorized).
  `db.setProfilingLevel(2)` is the owner's decision (`mongo-ops.md` for its cost).

## Reading executionStats

- Order: `nReturned` against `totalKeysExamined` and `totalDocsExamined` (near 1 is ideal, above about 10 needs an index: the module gate uses the same idea); the stage tree (`COLLSCAN`, `IXSCAN`, `FETCH`, `SORT`, `SORT_MERGE`, `PROJECTION_COVERED`, `LIMIT`);
  `indexBounds` (`[MinKey, MaxKey]` = no bound on that field); `rejectedPlans`; `queryHash` / `planCacheKey` to tie it to the profiler.
- Covered (docs examined 0): every filtered and projected field in one index, `_id` excluded or indexed, and no projected ARRAY path of a multikey index. A plan that flips by literal value is the plan cache at work (`mongo-playbooks.md`, Playbook A).

## Index rules

- Equality fields first, then the sort, then the range (ESR) is a default: measure the range's selectivity and the limit, because a range that is selective for every common value can read far fewer keys in range-before-sort order (30 against 1887) at the price of an in-memory sort that the module gate rejects, so keep ESR unless you measured both orders (Playbook B).
- A compound index serves its leading fields; a query that skips the first field cannot use it. Sort direction matters only for multi-field sorts: same or fully reversed is served, mixed is not.
- Partial over sparse (a sparse index silently omits documents); unique indexes for integrity; TTL for expiry (single field, dates only, never an exact deadline); a collation on an index is used only by queries with the same collation.
- Multikey: an index may cover two array fields, but a document holding arrays in both cannot be inserted (code 171); separate conditions on one array do not bound together, `$elemMatch` does.
- Every index costs write time and cache; hide, wait a full cycle of `$indexStats`, then drop. Plan builds off peak and watch replication; the build itself was not measured under load.
- Text search or fuzzy matching at scale: card `search-index-vs-database`.

## Aggregation pipeline

`$match` and `$sort` first so indexes serve them; the optimiser moves a `$match` ahead of `$project`, `$sort`, `$addFields` and group-key tests but not past a computed field or an accumulator. `$lookup` needs an index whose FIRST key is the foreign field once
the foreign collection is large, or the engine, form, disk setting or byte size rules the hash join out (Playbook C lists them; do not rely on it). `$group` and `$sort` spill at 100 MB (`allowDiskUseByDefault` is true on 8.0.34); `$facet` branches use no index. Pre-aggregate with `$merge`, with the staleness
contract of `views-and-materialisation.md`. Details and numbers: Playbook C.

## Document shape and consistency

Unbounded arrays, hot counters inside growing documents, time series (native collection against buckets), validators that do not touch existing documents, write and read concern, retryable writes, transactions, E11000 upserts and read-modify-write:
`mongo-schema-writes.md`. Read concerns and replicas: card `leader-follower-read-consistency`; for isolation levels see card `isolation-level-choice`.

## Gaps to check before claiming

Production topology, replica-set failure behaviour, sharding and its card (`partitioning-and-rebalancing`), profiler level 2 on a loaded server, backup and restore drills, Atlas-specific search. State each as a gap row, never as a settled answer (`mongo-ops.md`, "Not run here", lists the evidence to collect).
