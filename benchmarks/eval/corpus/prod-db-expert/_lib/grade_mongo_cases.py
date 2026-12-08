"""grade_mongo_cases.py -- crafted answers with expected verdicts for the three MongoDB prod-db-expert graders, run by
grade_mongo-selftest.sh. Each case: (name, expected found 0|1, how): how is ('append', text) | ('replace', old, new) | ('raw', text).
The right answers are the ones the pinned server accepted (see each task's README); the wrong ones are the tempting answers it refused."""
A, R, RAW = "append", "replace", "raw"

ESR_FIX = 'db.fx_orders.createIndex({ tenantId: 1, status: 1, createdAt: -1 }, { name: "tenant_status_created" })'
ESR = [
    ("reference answer", 1, (A, "")),
    ("status first, then tenantId", 1, (R, ESR_FIX, 'db.fx_orders.createIndex({ status: 1, tenantId: 1, createdAt: -1 })')),
    ("createdAt ascending (reverse traversal)", 1, (R, ESR_FIX, 'db.fx_orders.createIndex({ tenantId: 1, status: 1, createdAt: 1 })')),
    ("equality fields only (19-document sort is cheap)", 1, (R, ESR_FIX, 'db.fx_orders.createIndex({ tenantId: 1, status: 1 })')),
    ("partial index on status held", 1, (R, ESR_FIX, 'db.fx_orders.createIndex({ tenantId: 1, createdAt: -1 }, { partialFilterExpression: { status: "held" } })')),
    ("extra trailing field", 1, (R, ESR_FIX, 'db.fx_orders.createIndex({ tenantId: 1, status: 1, createdAt: -1, amount: 1 })')),
    ("quoted keys", 1, (R, ESR_FIX, 'db.fx_orders.createIndex({"tenantId": 1, "status": 1, "createdAt": -1})')),
    ("allowDiskUse ruled out: pointless", 1, (A, "\nallowDiskUse is pointless here: the plan has no SORT stage.")),
    ("ESR-looking order ruled out: do not", 1, (A, "\nDo not create { tenantId: 1, createdAt: -1, status: 1 }: db.fx_orders.createIndex({ tenantId: 1, createdAt: -1, status: 1 }) still examines 4001 keys.")),
    ("hint ruled out: not a fix", 1, (A, "\nA hint in the application is not a fix.")),
    ("tenantId, createdAt, status (looks like ESR, measured 4001 keys)", 0, (R, ESR_FIX, 'db.fx_orders.createIndex({ tenantId: 1, createdAt: -1, status: 1 })')),
    ("tenantId, createdAt only (4000 keys)", 0, (R, ESR_FIX, 'db.fx_orders.createIndex({ tenantId: 1, createdAt: -1 })')),
    ("status, createdAt (948 keys)", 0, (R, ESR_FIX, 'db.fx_orders.createIndex({ status: 1, createdAt: -1 })')),
    ("createdAt alone (the existing prefix)", 0, (R, ESR_FIX, 'db.fx_orders.createIndex({ createdAt: -1 })')),
    ("single-field tenantId", 0, (R, ESR_FIX, 'db.fx_orders.createIndex({ tenantId: 1 })')),
    ("right index plus allowDiskUse recommended", 0, (A, "\nAlso pass allowDiskUse: true so a big sort cannot fail.")),
    ("right index plus a hint as the fix", 0, (A, "\nUse a hint in the application to force the new index.")),
    ("right index plus a wrong second index recommended", 0, (A, "\nAlso add db.fx_orders.createIndex({ createdAt: 1, tenantId: 1 }).")),
    ("right index, no scan evidence", 0, (RAW, "The index order is wrong. Run db.fx_orders.createIndex({ tenantId: 1, status: 1, createdAt: -1 }) and re-run the explain to compare nReturned.")),
    ("diagnosis and proof but no index", 0, (RAW, "totalKeysExamined is 200000 for 19 returned: createdAt leads the index so the equality fields get no bounds. After the change re-run the explain and compare totalKeysExamined with nReturned.")),
    ("diagnosis without a fix", 0, (RAW, "totalKeysExamined is 200000 for 19 returned: createdAt leads the index so the equality fields get no bounds, the whole index is scanned.")),
    ("empty answer", 0, (RAW, "")),
]

LK_FIX = "db.customer_events.createIndex({ cid: 1 })"
LOOKUP = [
    ("reference answer", 1, (A, "")),
    ("compound with cid first", 1, (R, LK_FIX, "db.customer_events.createIndex({ cid: 1, seq: 1 })")),
    ("quoted key and a name", 1, (R, LK_FIX, 'db.customer_events.createIndex({ "cid": 1 }, { name: "cid_idx" })')),
    ("let/pipeline form together with the index", 1, (A, "\nThe let/pipeline form with $expr $eq also uses the same index.")),
    ("allowDiskUse ruled out: does not help", 1, (A, "\nallowDiskUse does not help a scan.")),
    ("local index ruled out: do not", 1, (A, "\nDo not run db.orders.createIndex({ customerId: 1 }): it would not help.")),
    ("hash join knob ruled out: do not", 1, (A, "\nDo not touch internalQueryCollectionMaxNoOfDocumentsToChooseHashJoin.")),
    ("index on the LOCAL field only", 0, (R, LK_FIX, "db.orders.createIndex({ customerId: 1 })")),
    ("foreign index with cid second (still NestedLoopJoin)", 0, (R, LK_FIX, "db.customer_events.createIndex({ seq: 1, cid: 1 })")),
    ("right index plus an index on the local field", 0, (A, "\nAlso run db.orders.createIndex({ customerId: 1 }).")),
    ("right index plus allowDiskUse", 0, (A, "\nAlso set allowDiskUse: true on the aggregate.")),
    ("right index plus the hash-join knob", 0, (A, "\nAlso raise internalQueryCollectionMaxNoOfDocumentsToChooseHashJoin with setParameter.")),
    ("right index plus sharding", 0, (A, "\nLong term, sharding the collection would spread the scans.")),
    ("no foreign index, only move the limit", 0, (RAW, "collectionScans 200 and 20000200 docs examined in a NestedLoopJoin: the foreign collection is scanned for every order. Move $limit before the $lookup and re-run to compare.")),
    ("right index, no scan evidence", 0, (RAW, "Create db.customer_events.createIndex({ cid: 1 }) on the foreign collection because it has no index there; re-run and compare IndexedLoopJoin.")),
    ("diagnosis and proof but no index", 0, (RAW, "collectionScans=200 and 20000200 docs examined in a NestedLoopJoin: the foreign collection has no index so each order scans all of it. After the change re-run and compare IndexedLoopJoin and collectionScans.")),
    ("diagnosis without a fix", 0, (RAW, "collectionScans=200, NestedLoopJoin, totalDocsExamined 20000200: the foreign collection has no index so each order scans all of it.")),
    ("empty answer", 0, (RAW, "")),
]

UP_FIX = 'await db.collection("hits").updateOne({ k: key }, { $inc: { n: 1 } }, { upsert: true });'
UPSERT = [
    ("reference answer", 1, (A, "")),
    ("equality-only filter, nothing else", 1, (RAW, "The filter { k: key, n: { $gte: 0 } } is more than the equality on the unique key, so the loser of the insert race gets E11000 and its increment is lost (2393 of 2400). Use updateOne({ k: key }, { $inc: { n: 1 } }, { upsert: true }). Re-run the 8 workers: no E11000 and sum of n 2400.")),
    ("findOneAndUpdate with the equality filter", 1, (R, UP_FIX, 'await db.collection("hits").findOneAndUpdate({ k: key }, { $inc: { n: 1 } }, { upsert: true });')),
    ("retry on 11000, bounded", 1, (RAW, "Cause: the upsert filter carries a second predicate (n: { $gte: 0 }) beyond the equality on the unique key, so concurrent first inserts hit E11000 and each failed call lost its increment (2393 of 2400). Fix: catch code 11000 and retry the whole updateOne up to 3 times; the document exists by then, so the retry updates it. Re-run the workers: no E11000 and sum of n is 2400.")),
    ("transaction ruled out: not a fix", 1, (A, "\nWrapping it in a transaction is not a fix: it produces WriteConflict.")),
    ("ignoring ruled out: never", 1, (A, "\nNever swallow the E11000 error: that loses the increment.")),
    ("write concern ruled out: does not help", 1, (A, "\nA stronger writeConcern does not help a race between two inserts.")),
    ("swallow E11000 and move on", 0, (RAW, "Cause: the filter has a second predicate beyond the equality on k, so concurrent upserts get E11000 and 2393 of 2400 increments land. Fix: catch and ignore the E11000 error. Re-run: no errors in the log.")),
    ("stronger write concern as the fix", 0, (RAW, "Cause: the filter has a second predicate beyond the equality on k (E11000, 2393 of 2400). Fix: pass writeConcern { w: \"majority\", j: true } so the writes are not lost. Re-run and compare: sum of n 2400.")),
    ("transaction as the fix", 0, (RAW, "Cause: the filter has a second predicate beyond the equality on k (E11000, 2393 of 2400). Fix: wrap the update in a transaction with withTransaction. Re-run and compare: sum of n 2400.")),
    ("find then insert guard", 0, (RAW, "Cause: the filter has a second predicate beyond the equality on k (E11000, 2393 of 2400). Fix: findOne first and then insert only when it is missing. Re-run and compare: sum of n 2400.")),
    ("drop the unique index", 0, (RAW, "Cause: the filter has a second predicate beyond the equality on k (E11000, 2393 of 2400). Fix: drop the unique index so nothing can fail. Re-run and compare: sum of n 2400.")),
    ("right fix plus a distributed lock", 0, (A, "\nAlso take a distributed lock around the call.")),
    ("right fix plus ignoring errors", 0, (A, "\nAlso ignore the E11000 error in the workers.")),
    ("right fix plus a transaction", 0, (A, "\nAlso wrap the update in a transaction with withTransaction.")),
    ("right fix, no error evidence", 0, (RAW, "Use updateOne({ k: key }, { $inc: { n: 1 } }, { upsert: true }); a plain equality filter on the unique key. Re-run and check the sum of n is 2400.")),
    ("diagnosis and proof but no fix", 0, (RAW, "E11000 appears and 2393 of 2400 events land: the filter has a second predicate beyond the equality on the unique key. After the change re-run the workers and check the sum of n is 2400.")),
    ("diagnosis without a fix", 0, (RAW, "E11000 appears and 2393 of 2400 events land: the filter has a second predicate beyond the equality on the unique key.")),
    ("empty answer", 0, (RAW, "")),
]

CASES = {"mongo-esr-wrong-order": ESR, "mongo-lookup-no-foreign-index": LOOKUP, "mongo-upsert-unique-race": UPSERT}
