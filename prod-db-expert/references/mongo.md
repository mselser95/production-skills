# MongoDB (secondary engine)

Same procedure as `SKILL.md`: evidence, one primary cause, cheapest fix, proof. Do not transplant PostgreSQL advice: planner, locks and statistics differ.

## What the module ships (db-mongo)

MongoDB 8.0, image pin 8.0.34, as a single-node replica set for dev and CI (keyFile, TLS only, SCRAM-SHA-256, no published port). Roles `app`, `readonly`, `migrator`, `monitor`, `root`.
Database `app`, collection `items` with a strict `$jsonSchema` validator and indexes declared in files and created by `migrations/0001_items.js`. An explain gate (`mongo/gates/explain-check.js`)
reads `mongo/queries/items.json` and FAILS on a COLLSCAN, an in-memory SORT, an examined-to-returned ratio over the file's limit (10), or a declared index no listed query uses. It does not gate time. No sharding, no production topology: a topology question is a gap row for the template owners.

## Evidence

- Plan: `db.coll.find(<filter>).sort(<s>).limit(n).explain("executionStats")`; aggregations: `db.coll.explain("executionStats").aggregate([...])`. Use real filter values.
- Indexes: `db.coll.getIndexes()`; usage: `db.coll.aggregate([{ $indexStats: {} }])` (counters reset on restart: judge over a full cycle).
- Sizes and counts: `db.coll.stats()` (or `db.coll.aggregate([{ $collStats: { storageStats: {} } }])`); server version `db.version()`.
- Slow operations: the module sets `operationProfiling.mode: slowOp`, `slowOpThresholdMs: 100` (`mongo/conf/mongod.conf`), i.e. profiling level 1: operations over 100 ms are written to `system.profile` (a capped collection, small write cost) and to the server log. The collection is per database: `db.getSiblingDB("app").system.profile.find().sort({ts:-1})`. Which module role can read it was NOT run here: reading needs `find` on `system.profile`, which MongoDB documents for `dbAdmin` and `clusterMonitor` and not for custom privileges on collection `""` (`app`, `migrator`, `mongo/bootstrap/10-roles.js`); try `monitor` first, and report an Unauthorized as a module gap. `db.setProfilingLevel(2)` (all operations) is a decision for the owner.

## Reading executionStats

- `winningPlan` stage tree: `COLLSCAN` (no index), `IXSCAN` (index), `FETCH` (document read), `SORT` (in-memory: bad on large inputs), `PROJECTION_COVERED` (covered: no document read), `SORT_MERGE`, `LIMIT`.
- `totalKeysExamined`, `totalDocsExamined`, `nReturned`: the efficiency measure is examined divided by returned; near 1 is ideal, above about 10 needs a better index (the module's gate uses the same idea).
- `executionTimeMillisEstimate` per stage (and `executionTimeMillis` for the whole query); `rejectedPlans` shows what lost. A plan that flips between runs suggests overlapping candidate indexes.
- Covered query: all filter and projected fields in one index and `_id` excluded or indexed: `totalDocsExamined` is 0.

## Index rules

- ESR: equality fields first, then sort fields, then range fields. A range before the sort forces an in-memory sort.
- Compound index prefixes serve queries on the leading fields; order by how many queries share the prefix. Sort direction must match, or be fully reversed, for multi-field sorts.
- Partial indexes (`partialFilterExpression`) for the hot subset; sparse behaviour for optional fields; TTL indexes for expiry; unique indexes for integrity.
- Multikey indexes (arrays) cannot be compound over two array fields; index size grows with array length.
- Every index costs write time and RAM; drop unused ones after a full cycle of `$indexStats`. Plan index builds off peak and watch replication; check the 8.0 build behaviour before promising no impact.
- Text search or fuzzy matching at scale: card `search-index-vs-database`.

## Aggregation pipeline

Put `$match` and `$sort` first so indexes serve them; `$project` early only to drop heavy fields. `$lookup` is a join per document: index the foreign field; a `$lookup` over large collections is a design smell (card `oltp-vs-analytics-store`). `$group` and `$sort` stages have a per-stage memory limit; spilling to disk depends on `allowDiskUse` and a server default that differs by version: check it on the pinned 8.0.34 before advising.
`$limit` after `$sort` allows a top-N sort. Avoid `$unwind` of large arrays before filtering. For reports on large data, pre-aggregate with `$merge` into a summary collection, with the same staleness contract as in `views-and-materialisation.md`.

## Document shape pitfalls

- Unbounded arrays inside one document (documents have a 16 MiB cap, and rewriting a big document on every push is expensive): use a separate collection or the bucket pattern.
- Fields that grow and move the document; deep nesting that defeats indexes; `$or` across fields without an index per branch.
- Storing numbers as strings (sorts and ranges break), mixed types in one field (an index sorts by type first).
- Schema drift: enforce with the validator; migrations in `migrations/`, never ad hoc scripts.
- Multi-document transactions exist (the module runs a replica set), but long ones hurt; prefer single-document atomicity by embedding what changes together (card `isolation-level-choice`).
- Read concerns and replicas: card `leader-follower-read-consistency`.

## Gaps to check before claiming

Production topology, sharding and its card (`partitioning-and-rebalancing`), profiler level 2 or a different threshold, backup and restore drills for Mongo, Atlas-specific search. State each as a gap row, never as a settled answer.
