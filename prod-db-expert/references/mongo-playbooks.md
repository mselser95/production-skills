# MongoDB playbooks: plans, indexes, pipelines (8.0.34)

Depth for `mongo.md` (read it first: module facts, the explain gate, the profiler). Same discipline: evidence, one primary cause, cheapest fix, proof.
Schema, writes and consistency: `mongo-schema-writes.md`. Profiler, `$currentOp`, `$indexStats`, sizes, roles, what was not run: `mongo-ops.md`.

Provenance: every `seen:` figure was produced on the pinned image (mongo 8.0.34, one-member replica set, data on tmpfs, 2 CPUs, 200k-300k small documents). Key and
document counts are exact and transfer; milliseconds are single-machine and only rank the cases. A claim without `seen:` is reasoning, not a measurement.
A statement that cannot be run against the real collection with real values is `cannot conclude: missing <input>`.

## Playbook A: read a find plan

Symptom: a `find` is slow, or the profiler lists it with a COLLSCAN or a large `docsExamined`.
Evidence: `db.orders.find(F).sort(S).limit(n).explain("executionStats")` with real literals (`"allPlansExecution"` adds the candidates that lost). Explain executes the query.
Read, in this order:
1. `nReturned` against `totalKeysExamined` and `totalDocsExamined`. Seen (200k docs, 41 matches): COLLSCAN keys 0, docs 200000; IXSCAN+FETCH keys 41, docs 41; covered keys 41, docs 0.
   Examined per returned near 1 is the goal and above about 10 is a finding; a LIMIT that stops early is the exception (keys 5 for 5 returned).
2. The stage tree, outer to inner. Seen shapes: `LIMIT>FETCH>IXSCAN` (index order serves the sort), `SORT>FETCH>IXSCAN` (blocking sort after the fetch), `FETCH>SORT>IXSCAN`
   (sort on the index keys first, then fetch only the top N: keys 400, docs 10), `SORT_MERGE` over two IXSCANs (`$in` ahead of the sort field: keys 6 for 2 values, limit 5),
   `SUBPLAN` (an `$or` planned per branch), `PROJECTION_COVERED`.
3. `indexBounds` of the IXSCAN: `[MinKey, MaxKey]` means that field adds no selectivity; `isMultiKey` and `multiKeyPaths` say which path is an array.
4. Per-stage `executionTimeMillisEstimate`, `rejectedPlans`, and `queryHash` / `planCacheKey` (the same values appear in the profiler).
Coverage (`totalDocsExamined: 0`, `PROJECTION_COVERED`) breaks silently; each seen on `(tenantId, status)`:
- `_id` left in the projection and not in the index: `PROJECTION_SIMPLE>FETCH`, docs 41 instead of 0. Add `_id: 0`.
- A projected field outside the index: FETCH, docs 41.
- Multikey: projecting the ARRAY field of a multikey index fetches (keys 2000, docs 2000); projecting a scalar field of the same index stays covered (docs 0). Only the array path breaks coverage, `multiKeyPaths` names it.
Blocking SORT: the in-memory limit is `internalQueryMaxBlockingSortMemoryUsageBytes`, 104857600 (100 MB). `allowDiskUseByDefault` is true on 8.0.34, so a big sort spills instead of failing. Seen with the limit
lowered to 1 MB to force it: `allowDiskUse: false` fails with `QueryExceededMemoryLimitNoDiskUseAllowed` (code 292); with disk allowed the SORT stage reports `usedDisk: true`, `spills: 83`,
`totalDataSizeSorted` 73 MB. A `SORT` that carries `limitAmount` keeps only N documents (top-N).
Plan cache (`db.coll.aggregate([{ $planCacheStats: {} }])`, `db.coll.getPlanCache().clear()` / `clearPlansByQuery(q)`): a plan is cached per query SHAPE, not per literal. Seen life cycle: after the first run an entry
exists with `isActive: false, works: 1`; the second run activates it; the same shape with a very different literal (a rare `a` value, then the common `a: 0`) replaced the cached `a_1` plan by `b_1`
(entry inactive again, `works` 2, 4, 8: it doubles each run); `createIndex` empties the entries of the collection. Forcing each index on the skewed query: `a_1` 114 ms against `b_1` 1 ms.
A "plan flip" therefore shows as a fast query turning slow for particular values, `queryHash` unchanged and `planCacheKey` / `winningPlan` different. Fix the cause (one index whose prefix serves both
literal families), not the cache; `hint()` only proves which plan is better.
Fixes ranked: a compound index (Playbook B); a partial index when the filter is a fixed subset; a covered shape; shrink what is returned (projection, limit). 8.0 `setQuerySettings` attaches an index hint to a query SHAPE
without a deploy. Seen: `db.adminCommand({ setQuerySettings: { find, filter, sort, limit, $db }, settings: { indexHints: { ns: { db, coll }, allowedIndexes: ["sc"] } } })` applied to other literals AND to a
different `limit`, explain then carries the settings, `$querySettings` lists them, `removeQuerySettings` undoes it. The forced plan was far worse for another tenant/status (keys 39587 against 41): same blast radius as a
pinned plan, so a dated stop-gap with an owner. `hideIndex("name")` makes the planner ignore an index that is still maintained (seen: COLLSCAN, `$indexStats` lists `spec.hidden`): the safe step before a drop.
Prove: the same explain after the change: examined per returned near 1, no `SORT` where the index should serve it, time down; then `$indexStats` (`mongo-ops.md`).
Do not: use `hint()` as the fix; read `executionTimeMillis` from one cold run; trust one literal for a skewed column.

## Playbook B: compound index design

Symptom: a query has an index "on all its fields" and still examines far more keys than it returns.
Evidence: Playbook A items 1 and 3 for each candidate order: `db.coll.find(q).sort(s).limit(n).hint(name).explain("executionStats")` on real data.
The ESR rule (equality, sort, range) is a default, not a law. Seen on 300k documents, `tenantId = 7` (6000 docs), sort `createdAt` descending, three orders: ESR `(tenantId, createdAt, amount)`,
ERS `(tenantId, amount, createdAt)`, RES `(amount, tenantId, createdAt)`; keys examined:
| range on `amount`, limit | matches | ESR | ERS | RES |
|---|---|---|---|---|
| `>= 9000`, 10 | 600 | 92 | 600 | 1579 |
| `>= 0` (all), 10 | 6000 | 10 | 6000 | 15799 |
| `>= 9000`, 1000 | 600 | 6001 | 600 | 1579 |
| `>= 9950`, 10 | 30 | 1887 | 30 | 78 |
ESR wins when the range keeps a large share of the equality group and the limit is small: the index order yields the answer and the scan stops early. It loses on keys when the range is selective: ESR walks the whole
equality group in sort order and tests the range per key (1887 keys for 30 matches), while ERS jumps to the matching range and sorts the few keys (`FETCH>SORT>IXSCAN`, documents fetched = the limit). The planner
without a hint picked ERS for the selective case and ESR for the unselective one. Range-before-sort is not free, three costs: (1) it adds an in-memory `SORT` stage, which the module's explain gate fails (`mongo.md`); (2) that sort grows
with the range's matches: seen on one tenant of 150000 documents, the same query with a range matching all of them read 150000 keys and sorted them (46 ms) where ESR read 10 keys (0 ms), and the sort is bounded only by the 100 MB limit, past which it spills or fails (Playbook A);
(3) the plan cache keys on the query shape, so the order that suited the selective literal is what gets cached. Seen with both indexes present: the cache primed by the selective value (`ERS`, `works` 161) was replaced by `ESR` (`works` 10) on the first unselective run, with no slow run, so the
replan protected us here; the cached plan is reused until its work exceeds roughly ten times the cached works (about 1600 here), so a middling range still pays a bounded excess, and with ERS as the ONLY index there is nothing to replan to. Rule: keep equality-sort-range as the default unless the range is selective for EVERY common
value; otherwise measure both orders on the real distribution and accept the bounded sort knowingly (and say so in the findings).
Equality on every leading field is the part that is never negotiable; the order that costs most is a sort field first (seen, `tenantId = 7, status = "held"`, sort `createdAt`, limit 20, 19 matches):
`(createdAt, tenantId, status)` keys 200000; `(tenantId, createdAt, status)` 4001; `(status, createdAt, tenantId)` 949; `(tenantId, status, createdAt)` 19, and so are `(status, tenantId, createdAt)`, `createdAt` ascending, and a
partial `(tenantId, createdAt)` with `partialFilterExpression: { status: "held" }`. An equality-only `(tenantId, status)` also reads 19 keys and sorts them in memory: the sort field after the equalities matters once the group is large.
Prefixes (seen on `(tenantId, kind, createdAt)`): `{tenantId}` keys 6000; `{tenantId, kind}` 3000; `{kind}` and `{kind, createdAt}` COLLSCAN (a missing leading field disqualifies the index); `{tenantId, createdAt range}` with `kind`
skipped: `kind` bounds `[MinKey, MaxKey]`, the `createdAt` bound still applies, keys 4003 for 4000 returned against 6000 for the tenant.
Sort direction (seen, index `(kind: 1, amount: -1)`): a single-field sort in either direction is served; multi-field `(1, -1)` and the full reverse `(-1, 1)` are served; mixed `(1, 1)` falls to `SORT>COLLSCAN`
(docs 300000); an equality on `kind` then sort `amount: 1` is served (the index is walked backwards).
Two ranges: both fields get `indexBounds`, but the scan still walks the whole first range and tests the second per key (keys 6999 for 5000 returned): the first range field is the one that bounds the scan.
Multikey (seen): an index over two array fields can be created on empty data; inserting a document with both as arrays fails (code 171, "cannot index parallel arrays") and building over existing such documents fails.
`{ tags: { $gt: 3, $lt: 7 } }` is two independent conditions on an array: bounds `(3, inf]` only, and `[1, 9]` matches (one element above 3, another below 7); `$elemMatch` gives `(3, 7)` and needs one
element to satisfy both. On a compound over array-of-subdocument paths the separate-condition form leaves the second field at `[MinKey, MaxKey]`; `$elemMatch` bounds both (keys 2 against 1). Use `$elemMatch` when both conditions describe one element.
Partial against sparse (seen): a partial index `{ customerId: 1 }` with `partialFilterExpression: { status: "open" }` is used only when the query implies the filter (`status: "open"` plus anything: IXSCAN; no `status`
predicate: COLLSCAN; `status: { $in: ["open", "paid"] }`: COLLSCAN). It was 254 KB against 1.15 MB for the full index (41k of 200k documents). A sparse index omits documents without the field, silently: a sort on the field with the sparse
index hinted returned `[3, 1]` where the collection holds `[2, 3, 1]`; `{ x: { $exists: false } }` and `{ x: null }` on a sparse index were COLLSCAN (a regular index answers `{ x: null }` with IXSCAN and both documents). Prefer
partial over sparse; a unique partial index with `{ email: { $type: "string" } }` lets many documents lack the field (a repeated `a@x`: E11000; two documents with no email: fine).
Collation (seen, index `{ name: 1 }` with `{ locale: "en", strength: 2 }`): the query without a collation: COLLSCAN; the same collation: IXSCAN, keys 50; strength 1, `numericOrdering: true`, or locale `fr`: COLLSCAN. Hinting the
index without the collation does not error: it answers with binary comparison (0 rows for `ALICE5`; 50 with the collation). A collection created with a default collation makes plain queries use it and its index (50 rows against 0
under `simple`), so set it at creation. A case-insensitive regex (`/^alice5/i`) cannot use the index (COLLSCAN); `/^c4/` on a plain index scans the prefix range (keys 11001), `/c4/` scans every key (50000).
TTL (seen): the expiry thread wakes every `ttlMonitorSleepSecs` = 60. 100000 already-expired documents were gone within 50 s of creating the TTL index, in one pass (`serverStatus().metrics.ttl`: `passes` 2 to 3, `deletedDocuments` 100000), so
a document disappears after its expiry plus up to a monitor interval plus any backlog: never an exact deadline. Limits: TTL indexes are single-field (a compound one fails, code 67), refused on `_id`, and act only on date values: a
number, a string and a missing field never expire; an array of dates expires by its EARLIEST element (a document holding "now" and "a day ago" was deleted). Changing `expireAfterSeconds` through `createIndex` fails
(`IndexOptionsConflict`); use `collMod` with `index: { keyPattern, expireAfterSeconds }`. The deletions are ordinary replicated deletes that maintain every index: load, oplog and replication volume scale with the wave, and for
millions of rows per day dropping a time-partitioned collection is cheaper. The lag of a very large backlog on a loaded server was not reproduced (not run).
Fix: create the candidate, re-explain, `hideIndex` the old one, watch `$indexStats` over a cycle, then drop. A build competes for I/O and the replicas replay it: off peak, watch lag.
Prove: examined per returned near 1 for every query shape that used the old index, not only the one under repair; every index adds work to every insert and to updates of its fields.
Do not: apply ESR without the range's selectivity; put a sort or range field before an equality field; add one index per field and hope for intersection.

## Playbook C: an aggregation pipeline is slow

Symptom: `aggregate` slow, large intermediate counts, `$lookup` cost per input document, spills.
Evidence: `db.coll.explain("executionStats").aggregate(pipeline)`; read the stage tree and, for `EQ_LOOKUP`, its `strategy`; the profiler `planSummary`, `docsExamined`, `usedDisk`.
What the optimiser does alone (seen on 200k documents, index `(tenantId, createdAt)`):
- `$match` after `$project`, after `$sort`, after `$addFields` (the part not depending on the computed field), after `$group` when it tests the group `_id`, and through a `$project` rename: moved to the front and served by the index (keys 4000, or 5 with the sort and limit).
- A `$match` on a computed field or an accumulator stays where it is: after `$group`, `{ n: { $gt: 10 } }` left a COLLSCAN of 200000 documents.
- `$sort` + `$limit` become one top-N `SORT` (`limitAmount: 5`, `usedDisk: false`); `$lookup` then `$limit` and `$limit` then `$lookup` produced the same explain tree, `EQ_LOOKUP > LIMIT(20) > COLLSCAN` (and timed the same, 349 and 362 ms): the limit runs first.
- Nothing is pushed INTO `$facet` (below).
`$lookup` (seen; `orders` against a foreign collection, `localField: customerId`, `foreignField: cid`):
| foreign side | strategy | time |
|---|---|---|
| 5000 docs, no index, 1000 inputs | `HashJoin` | 22 ms |
| 100000 docs, no index, 100 / 200 / 400 inputs | `NestedLoopJoin` | 3526 / 7596 / 13852 ms |
| same, `{ cid: 1 }` index, 100 / 400 / 4000 inputs | `IndexedLoopJoin` | 17 / 40 / 270 ms |
The unindexed nested loop scans the whole foreign collection once per input document (`collectionScans: 200`, `totalDocsExamined: 20000200` for 200 inputs x 100000 docs): cost is inputs times foreign size. Without an
index the server may hash-join, only under ALL of these (each seen, 8.0.34): the slot-based engine (with `internalQueryFrameworkControl` forced to `forceClassicEngine` the same 5000-document join showed no hash join and took 3358 ms against 39 ms); the
`localField` / `foreignField` form (the `let` / `pipeline` form ran in the classic engine, 5352 ms); disk use allowed (`allowDiskUse: false` gave `NestedLoopJoin`, 4184 ms, so a service that sets it false silently loses the hash join); at most
`internalQueryCollectionMaxNoOfDocumentsToChooseHashJoin` = 10000 foreign documents AND at most `internalQueryCollectionMaxDataSizeBytesToChooseHashJoin` = 100 MB (5000 documents of about 30 KB, 150 MB, gave `NestedLoopJoin`: the byte threshold applies on its own). Not run: a sharded foreign
collection, and a collation that differs from the foreign collection's (a query collation of `en` still hash-joined here). So do not rely on it: a join that is fast on a small staging copy collapses at production size, and the practical answer stays the foreign-field index. What did NOT help (seen, 200 inputs): an index on the LOCAL field (3179 ms, still `NestedLoopJoin`); a foreign index with `cid` not first, `(seq, cid)` (still `NestedLoopJoin`);
`allowDiskUse` (6467 ms); the `let`/`pipeline` form with `$expr: { $eq }` and no index (6246 ms; with the index 11 ms); raising the hash-join document cap (146 ms: an internal parameter, a diagnostic and not a fix). Fix: an index on the foreign
field as its FIRST key (`db.customer_events.createIndex({ cid: 1 })`: 4149 ms to 7 ms); or stop joining on the hot path (embed what is read together, `mongo-schema-writes.md`), or pre-join with `$merge`.
`$group` memory (seen, 300000 groups): classic `$group` is limited by `internalDocumentSourceGroupMaxMemoryBytes` (104857600); the slot-based engine that ran this pipeline by
`internalQuerySlotBasedExecutionHashAggApproxMemoryUseInBytesBeforeSpill` (also 100 MB). Lowering only the first changed nothing, so know which engine ran (`queryFramework` in explain). At a 1 MB limit `allowDiskUse: false` failed with
`QueryExceededMemoryLimitNoDiskUseAllowed`; with disk allowed explain showed `usedDisk: true`, `spills: 15`, `spilledBytes` 5.4 MB, 1048 ms against 257 ms in memory; with no option it spilled too (`allowDiskUseByDefault`). A spill is correct and
about 4x slower: cut the input first (indexed `$match`, a time bound, project away heavy fields).
`$facet` (seen): its branches read the stage's input and cannot use an index: a `$match` INSIDE the branches examined 300000 documents (230 ms); the same `$match` BEFORE `$facet` used the index (keys 6000, 9 ms). The output is one
document capped at `internalQueryFacetMaxOutputDocSizeBytes` (100 MB; error 4031700 past it).
Pagination (seen, 300k documents, sort `(createdAt: -1, _id: 1)` served by an index of that shape): `skip(N)` walks N index keys and fetches only the page: skip 0 keys 20, 4 ms; skip 100000 keys 100020, 45 ms; skip 250000 keys 250020, 113 ms
(documents examined stay 20). The range form `{ $or: [{ createdAt: { $lt: a } }, { createdAt: a, _id: { $gt: i } }] }` with the same sort: keys 20, 0 ms (`SUBPLAN>...>SORT_MERGE>IXSCAN`). The sort must end in a unique field (`_id`) so equal values at a
page edge are neither repeated nor skipped (reasoning, not run). Deep `skip` to range is a CONTRACT CHANGE: keep the old path until clients move.
Fixes ranked: index the first `$match` and `$sort`; `$match` first; project before `$group`; limit before `$lookup` and index its foreign side; `$merge` into a summary collection with a stated staleness (`prod-new/modules/cache-patterns/patterns/contracts/materialized_view.md`).
Prove: documents entering the costly stage fell, `strategy` and `usedDisk` as intended, time down on the same data volume. Stop: scans of the whole collection for a report are a store decision (`prod-architect`).
Do not: raise `allowDiskUse` or memory parameters as the fix for a pipeline that should not read that much; trust a `$lookup` timed on a small collection.
