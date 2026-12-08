#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: the $lookup has no index on its foreign side. plan.txt shows EQ_LOOKUP with strategy NestedLoopJoin against test.customer_events and collectionScans=200: for each of the 200 input orders the server
scans the whole 100000-document foreign collection, so totalDocsExamined is 20000200 (200 x 100000, plus the 200 orders) and the run takes about 4 s, while the outer side is cheap (an IXSCAN on
tenantId_1_createdAt_-1, totalKeysExamined 200). stats.txt confirms customer_events has only the _id index. Cost grows as input documents times foreign documents.

Fix: index the foreign field that the $lookup matches on, on the foreign collection:
  db.customer_events.createIndex({ cid: 1 })
The strategy becomes IndexedLoopJoin and each input order does an index lookup instead of a scan. (A compound index with cid FIRST also works; an index where cid is not the leading key does not.)
Cost: one index on a 100000-document collection, built online, plus its write cost on every insert into customer_events; Rollback: db.customer_events.dropIndex("cid_1") (or hideIndex first to test).
Do not index the local field customerId on orders: the lookup probes the foreign side.

Proof: re-run the same explain("executionStats"): expect strategy IndexedLoopJoin, collectionScans 0, totalDocsExamined near the number of matching events (about 20 per order, 4000 in all) instead of 20000200,
and the time down from seconds to milliseconds; compare before and after on the same data.
Not measured here: the production size of customer_events, which decides whether the server would hash-join without an index (it does so only for small foreign collections).
ANS
