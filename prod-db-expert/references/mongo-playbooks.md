# MongoDB playbooks (8.0)

Depth for `mongo.md`, which holds the module facts and the basic index rules; read it first. Same discipline: evidence, one primary cause, cheapest fix, proof. Mongo shell
syntax throughout. Limits and defaults named below (100 MB stage memory, disk spill on by default, `hideIndex`, `$planCacheStats`) are from memory, not run here: verify on your server with `db.version()` and `db.adminCommand({ getParameter: 1, allowDiskUseByDefault: 1 })`. A statement that cannot be run against the real collection with real values is `cannot conclude: missing <input>`.

## Playbook A: read a find plan

Symptom: a `find` is slow or the profiler (`system.profile`, slow operations over 100 ms in this module) lists it.
Evidence:
```js
db.orders.find({ tenantId: 7, status: "open" }).sort({ createdAt: -1 }).limit(50).explain("executionStats")
db.orders.find({ tenantId: 7, status: "open" }).sort({ createdAt: -1 }).limit(50).explain("allPlansExecution")   // also shows the candidates that lost
```
Read, in order:
1. `nReturned` versus `totalKeysExamined` versus `totalDocsExamined`: in an index-scan-then-fetch plan documents examined cannot exceed keys examined (each fetch follows a key).
   Keys far above returned: the index bounds are loose (a range on an early field, or a predicate the index only partly covers). Docs about equal to keys, both far above returned: a filter applied
   AFTER the fetch (the predicate is not in the index, or only a prefix is). Docs 0 with keys above 0: a covered query. Near 1 is ideal; above about 10 deserves a better index.
2. Stage tree: `COLLSCAN` (no usable index), `IXSCAN` then `FETCH`, an in-memory `SORT` (the sort order is not supplied by the index; check `usedDisk` and the 100 MB sort limit), `SORT_MERGE`
   (an `$in` on an early field produced several sorted streams, merged), `PROJECTION_COVERED` (covered).
3. `indexBounds` in the `IXSCAN`: `[MinKey, MaxKey]` on a field means that field is scanned without bounds, usually because an earlier field is a range or the predicate does not match the key.
4. `executionTimeMillisEstimate` per stage: where the time goes; `rejectedPlans` and the plan cache (`$planCacheStats`) show whether a cached plan is stale.
Fixes ranked: a compound index following equality, sort, range (ESR): `db.orders.createIndex({ tenantId: 1, status: 1, createdAt: -1 })`; a partial index when the filter is a fixed
subset (`partialFilterExpression: { status: "open" }`; the query's predicate must imply the partial filter or the index is not used); a covered query (all filtered and returned fields in the
index, `_id` excluded or indexed); `hint()` only as a diagnostic, never as the fix. MongoDB 8.0 is said to add persistent query settings that attach an index hint to a query shape
without a code change (from memory, not run here: the exact command and how to read the settings are unverified; check the 8.0 release documentation for your server before using it): a stop-gap with the same blast radius as any pinned plan.
Risks: each index costs write time and cache; building one on a large collection competes with traffic: build on a secondary-first schedule off peak and watch replication lag.
Prove: the same `explain("executionStats")` after the change: keys and docs examined near returned, no `SORT` stage, time down; plus `$indexStats` over a full cycle shows the new index in use and none newly idle.
Stop: when the plan is index-only on the right index and the time is serialisation or network, the fix is projection or result size; if the access pattern needs joins across big collections, hand to `prod-architect`.

## Playbook B: ESR in the awkward cases

- Equality on several fields: order those among themselves by how many queries share the prefix; the one used alone most often goes first.
- `$in` behaves like several equalities for index bounds but breaks sort order when it precedes the sort field: the plan shows `SORT_MERGE`; if the `$in` list is long, a smaller list per query or a separate index shape helps.
- Range on two fields: only the first range field gets tight bounds; the second is filtered inside the index scan. Put the more selective range first, or make one an equality bucket.
- Sort in two directions across fields needs the same or the fully reversed directions in the index; a mixed direction needs a matching index.
- Multikey (array) fields: bounds on two array fields cannot both be tight; a compound index cannot hold two array fields from the same document.
- Text comparison with a collation: the query must use the index's collation or the index is ignored.
Evidence for each is `indexBounds` and the stage tree of Playbook A.

## Playbook C: an aggregation pipeline is slow

Symptom: `aggregate` slow, `allowDiskUse` spills, or large memory.
Evidence:
```js
db.orders.explain("executionStats").aggregate([
  { $match: { tenantId: 7, createdAt: { $gte: ISODate("2026-01-01") } } },
  { $group: { _id: "$status", n: { $sum: 1 }, total: { $sum: "$amount" } } },
  { $sort: { total: -1 } }
])
```
Read: stages that start the pipeline (`$match`, then `$sort`) can use an index; once a stage transforms documents (`$group`, `$project` that renames, `$unwind`, `$lookup`), later `$match` stages
cannot. The optimiser moves a `$match` ahead of a stage when it does not depend on what that stage computed, and coalesces `$sort` with `$limit` (top-N sort keeps only N documents),
`$lookup` with a following `$unwind`, and adjacent `$match` stages: look at the explained pipeline to see what it actually ran. `$group` and `$sort` have a per-stage memory limit (100 MB); past it
they spill to disk when allowed (on by default in current versions), which is correct but slow: the plan shows `usedDisk`. `$facet` runs its sub-pipelines on the same input and its inner stages do not use indexes.
`$lookup` is a join per input document: it needs an index on the foreign field, and a lookup over large collections is a design finding (`oltp-vs-analytics-store`).
Fixes ranked: put `$match` first and make it indexable; project away heavy fields before `$group`; cut input by a time bound; a `$sort`+`$limit` pair; pre-aggregate with `$merge` into a summary collection with a stated staleness
(the contract in `prod-new/modules/cache-patterns/patterns/contracts/materialized_view.md`); the bucket or computed pattern in the document shape when the same aggregate is asked on every read.
Prove: the explain's input documents to the `$group` stage fell, `usedDisk` false, total time down on the same data volume.
Stop: scans of the whole collection for a report are a store decision (`prod-architect`); this skill supplies docs examined and time per run.

## Playbook D: covered queries and index-only reads

Symptom: a hot read fetches documents only to return two fields.
Fix: index every filtered and projected field and project only those: `db.users.find({ tenantId: 7 }, { _id: 0, email: 1 })` with an index `{ tenantId: 1, email: 1 }`.
Evidence: `totalDocsExamined: 0` and `PROJECTION_COVERED`. A multikey index over an array field in the projection cannot cover that field; a sharded collection needs the shard key in the index to cover.
Cost: a wider index, more write cost. Prove: docs examined 0, latency down. Stop: when the covering index duplicates a wider one, drop the narrower.

## Playbook E: write and storage costs

- Write amplification is index count: `$indexStats` over a full cycle finds idle indexes; drop only after a cycle and with a rebuild plan (hide first: `db.coll.hideIndex("name")` lets you test without dropping).
- Large updates: batch with `bulkWrite` (ordered false when order does not matter) in bounded groups; an unbounded array that grows on each update makes ever larger documents and runs into the 16 MiB cap (use a separate collection or the bucket pattern).
- Retention: a TTL index deletes in the background in a single thread and is not instant; large expiry waves lag behind; partition by time into collections when drops must be cheap.
- Transactions: keep them short; multi-document transactions on hot documents retry on write conflicts (`TransientTransactionError`): the application must retry the whole transaction.
Evidence: `db.currentOp()`, `serverStatus().opcounters`, `$collStats` storage stats, replication lag from the replica set status. Prove with throughput and lag during the change.
