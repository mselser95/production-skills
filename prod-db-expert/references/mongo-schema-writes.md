# MongoDB playbooks: schema, writes and consistency (8.0.34)

Depth for `mongo.md`; plans, indexes and pipelines are in `mongo-playbooks.md`, operations evidence in `mongo-ops.md`. Provenance as there: `seen:` = produced on the pinned image
(8.0.34, a one-member replica set, tmpfs, 2 CPUs); counts are exact, milliseconds only rank cases; anything without `seen:` is reasoning. What a single node cannot show is stated under each topic and listed in `mongo-ops.md`.

## Playbook D: document shape (embed, reference, unbounded arrays)

Symptom: updates slow down as a document grows; `BSONObjectTooLarge`; a hot document serialises writers.
Evidence: `bsonsize(doc)` in mongosh; `db.coll.aggregate([{ $project: { n: { $size: "$arr" }, b: { $bsonSize: "$$ROOT" } } }, { $sort: { b: -1 } }, { $limit: 10 }])` for the largest documents; array growth rate from the writer.
Seen: `$push` of a 200-byte element 200 times into one document: 2.5 ms each at 45 KB; 2000 more: 1.9 ms each at 505 KB (the push itself is flat at that size). The cost shows on the OTHER updates of a big document: 1000 `$inc` of a counter
field took 8817 ms on a 6.8 MB document and 1299 ms on an empty one (6.8x); the mechanism was not established here (document rewrite size is a hypothesis, not a measurement). A `$set` of 15.9 MB succeeded; a `$push` taking it past the cap failed with code 10334 (BSONObj size
31808913 over 16793600). Client-side, a 17 MB insert fails in the driver before the server sees it. A bounded array: `$push: { ev: { $each: [x], $slice: -10 } }` kept the last 10 of 50 pushes.
Rules of thumb that follow: embed what is read together and is bounded by the business (an order's lines, not a customer's events); reference what grows without a bound or is written independently (comments, events, readings: one
document each, or buckets); never let one document be both the hot counter and the growing list. A reference costs a second read or a `$lookup` (Playbook C: index the foreign side).
Fix: move the unbounded array to its own collection (index `(ownerId, ts)`); backfill in batches (`bulkWrite`, bounded groups); cap with `$slice` when only the recent window matters. Rollback: the old field stays until readers move.
Prove: `bsonsize` p99 falls, the counter update latency matches a small document's, no 10334 in logs. Do not: pre-size by padding; store an unbounded history in the same document as hot fields.

## Playbook E: time series, bucket pattern against native collections

Symptom: a metrics or event collection is mostly index and storage; range reads per source are slow or large.
Evidence: `$collStats` with `storageStats` (the time-series collection is a view: `db.coll.stats()` shows `count` undefined; read `aggregate([{ $collStats: { storageStats: {} } }])`, and `system.buckets.<name>` for buckets), plus the real query's explain.
Seen: 300000 readings, 100 sources, one per minute, three layouts of the same data:
| layout | documents | data | storage | indexes | total |
|---|---|---|---|---|---|
| one document per reading, index `(sensor, ts)` | 300000 | 20.7 MB | 8.3 MB | 12.1 MB | 20.4 MB |
| hand-made hourly buckets (60 readings in an array), index `(sensor, start)` | 5000 | 13.5 MB | 3.8 MB | 0.2 MB | 4.1 MB |
| native time-series (`timeField`, `metaField`, `granularity: "minutes"`) | 300 buckets | 1.9 MB | 0.2 MB | 0.24 MB | 0.45 MB |
The synthetic values are very regular, so the native ratio is an upper bound; the order of magnitude (indexes dominate the flat layout; buckets remove most index entries) is what transfers. Native buckets here closed at 1000 measurements
(`numBucketsClosedDueToCount` 200 of 300); the default `(meta, time)` index was created for you.
Queries (seen, mean of repeated runs): one source, one hour, average: flat 1.6 ms, buckets 1.6 ms (with `$unwind` and a second `$match`), native 1.8 ms. All sources, one day (144000 readings): flat 170 ms, buckets 115 ms, native 18.6 ms.
Single-reading inserts (1000 calls): flat 929 ms, native 985 ms, bucket upsert-with-`$push` 1797 ms (a rewrite of a growing array: see Playbook D). Batch inserts into the native collection group by source and time: send arrays.
Choose: native time-series for append-mostly measurements with a source id and a time (the server owns bucketing, compression and the index); hand-made buckets only for a shape native collections do not support (frequent
updates of past points, per-bucket pre-aggregates you query as documents). Not shown: retention with `expireAfterSeconds` on a native collection at volume, secondary-index builds on a large native collection, behaviour past `granularity` choices.
Prove: the same query set on a copy of real volume, storage from `$collStats`. Do not: pick a `granularity` that does not match the arrival rate (it sets the bucket span); keep a flat copy "just in case" without a retirement date.

## Playbook F: schema validation (what it enforces and what it does not)

Symptom: bad data keeps appearing, or a new validator is proposed.
Evidence: `db.getCollectionInfos({ name: "c" })[0].options` (validator, `validationLevel`, `validationAction`); the offenders: `db.c.find({ $nor: [{ $jsonSchema: <the schema> }] })`.
Seen (`$jsonSchema` with `required: ["qty"]`, `qty` an int `>= 0`, added by `collMod` to a collection already holding `{ qty: "many" }`):
- The existing invalid document stays readable; nothing rewrites or flags it. It also cannot be touched afterwards: under `validationLevel: "strict"` an update of ANY field of it fails (code 121), even `$set: { z: 1 }`.
- `validationLevel: "moderate"` skips validation for documents that were already invalid, so that update succeeds; a valid document updated to an invalid value still fails.
- `validationAction: "warn"` accepts the bad insert and writes a "Document would fail validation" line to the log; use it to measure before you enforce.
- `bypassDocumentValidation: true` on the write skips the validator (needs the privilege): a migration tool can write what the app cannot.
- Fields the schema does not mention are accepted (no `additionalProperties: false`): a validator is an allow-list only where you say so. mongosh stores an integral JS number as int32 (a bare `7` passed); an explicit `Double(5)` and `Double(5.5)` were both rejected (121), so a driver that sends doubles fails an `int` bsonType.
So: a validator constrains FUTURE writes. Clean the existing data first (count with the `$nor` query, fix in batches), then `strict` + `error`; roll out `warn` first, read the log, switch. A validator is not a substitute for a unique index (it
cannot see other documents) nor for application checks that cross documents.
Prove: the offender query returns 0, the app's write paths succeed against `error`, the migration role's bypass is deliberate. Do not: turn on `strict` over dirty data (every update of an old document starts failing).

## Playbook G: write concern, read concern, retries, transactions

Symptom: "we lost an acknowledged write", "reads showed data that vanished", duplicate side effects after a timeout, transactions that fail or slow everything.
What one node can and cannot show: it shows the options are accepted, their local latency, and error behaviour; it CANNOT show failover loss, rollback of an acknowledged `w: 1` write, majority-commit delay across nodes, or stale
secondary reads (there is no second member, and `j: true` on tmpfs proves nothing about disks). Those need a 3-member set (not run here).
Seen (one member): insert latency `w: 1` 0.75 ms, `w: 1, j: true` 0.97 ms, `w: "majority"` 0.72 ms, `w: 0` 0.10 ms (unacknowledged: the client learns nothing, errors included). `w: 2` on a one-member set fails at once with
`UnsatisfiableWriteConcern` (code 100). The deployment default shown by `getDefaultRWConcern` was `w: "majority"`; set the concern you need in the client or the URI anyway (`CLIENT.md`). `readConcern` `local`, `available`, `majority`,
`linearizable` were accepted by `count`.
Combinations, as reasoning (needs a cluster to prove): `w: 1` + `local` can lose the write on failover and can read data that later rolls back; `w: "majority"` + `majority` reads only committed data and survives one failure; `linearizable`
reads cost a round trip to confirm primacy; causal consistency needs majority on both sides. State which combination each code path needs before reviewing it.
Retryable writes (seen, drivers do this with `retryWrites=true`; raw commands with a session id and a transaction number): resending the same `lsid` + `txnNumber` returned the first result with `retriedStmtIds: [0]` and did NOT apply again
(balance 90 after two sends of a -10 update); the same `txnNumber` with a DIFFERENT update returned success and was NOT applied: a client-bug hazard, not a feature (never hand-manage session ids or transaction numbers; let the driver do it, or an update can be dropped without an error); an older `txnNumber` after a newer one fails ("Retryable write ... prohibited"); the same update sent twice WITHOUT a
`txnNumber` applied twice (89 to 87). Consequence: a driver retry is safe, an application-level retry of a `$inc` after a timeout is not (the first attempt may have landed): use an idempotency key (unique index) or a conditional update.
Transactions (seen): an uncommitted write was invisible outside (100) and visible inside (95); an outside write to the same document waited and hit `MaxTimeMSExpired` at 1500 ms; two transactions on one document: the second fails at
its write with `WriteConflict` carrying the `TransientTransactionError` label (the application must retry the WHOLE transaction); creating a collection implicitly inside a transaction worked. `transactionLifetimeLimitSeconds` = 60.
Cost (1000 iterations of two inserts): no transaction 960 ms; one transaction per pair 1176 ms (+22% on one node); one transaction of 2000 inserts 802 ms; the same 2000 documents in one `insertMany`: 19 ms. Use a transaction when two documents must change
together; prefer single-document atomicity (embed) or a batch API otherwise. A transaction across nodes pays a majority commit: not measured.
Do not: hand-roll retries around non-idempotent writes; mix `w: 1` writes with majority reads and call it consistent; hold a transaction open across a network call.

## Playbook H: upsert races, E11000, and atomic updates

Symptom: intermittent `E11000 duplicate key` from an upsert, duplicate documents, a counter that drifts below the number of events.
Evidence: the exact error (`keyPattern`, `keyValue`), the upsert's FILTER (not just the key), the unique indexes, and the count of events against the stored total.
Seen (8 processes x 300 keys, same keys in the same order, unique index on `k`; sum of `n` should equal events):
| upsert | result |
|---|---|
| filter `{ k }` only (6 workers: 1800 events) | 0 errors, 1800 |
| filter `{ k, n: { $gte: 0 } }` (6 workers) | 19 E11000, 1781 |
| filter `{ k, n: { $gte: 0 } }` (8 workers, 2400 events, two runs) | 11 and 7 E11000, 2389 and 2393 |
| the same with `writeConcern: majority, j: true` | 7 E11000, 2393 |
| the same inside a transaction | `WriteConflict` errors, 1574 of 1800 |
| the same, error caught and ignored | 2397 |
| find, then insert if missing | 4 E11000, 2396 |
| the same filter, E11000 caught and the call retried (up to 5) | 2400 (1 retry) |
| filter `{ k }` through `findOneAndUpdate` | 0 errors, 2400 |
| NO unique index, filter `{ k }` only (6 workers) | 418 documents for 300 keys, sum right (1800) |
Reading: the zero-error result with a key-only filter is the server's own internal retry of an upsert that hit a duplicate key. It applies only when the filter is an equality on exactly the fields of the unique index (every field of a compound one) and the update does not change those fields. Seen
the counter-cases (8 workers x 300 keys): a compound unique `(a, b)` with a filter on `a` alone: 32 E11000; an update that changes the key (`$set: { k: k + "x" }`): E11000 on nearly every call; equality on all of `(a, b)`: 0 errors. With any other filter the loser's call fails with E11000 and its
update never applied. Catch-and-retry (below) is the general answer; the key-only filter is the special case that needs no code. The unique index is what turns a silent duplicate into a visible error: never drop it to "fix" the error. Write concern and transactions do not help (different problem); ignoring the error loses the increment.
Fix, cheapest first: make the upsert filter the unique key alone and move other conditions into the update (`$setOnInsert`, `$set`, an aggregation-pipeline update); if another predicate is genuinely needed, catch code 11000 and retry the same call a
bounded number of times (the document exists by then). Rollback: restore the filter. Prove: the same concurrent run, repeated (the race is rare), zero E11000, total equal to events.
Atomic updates (seen, 4 processes x 500 increments on one document, expected 2000): read, add one in the app, write back: 546; the same guarded by the old value (`updateOne({ _id, n: old }, ...)` in a retry loop): 2000; `$inc` in the server: 2000.
A read-modify-write without a version guard loses most concurrent updates; `$inc`, `$push`, `$set` on the same document are atomic by themselves; `findOneAndUpdate` returns the document and changes it in one step (queue "claim one job"); it was
not separately run for the claim pattern here.
Do not: read, compute, write for counters or balances; rely on a prior `findOne` to prevent duplicates; treat E11000 as success without checking the effect landed.
