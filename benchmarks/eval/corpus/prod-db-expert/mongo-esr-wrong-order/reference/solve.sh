#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: index field order. The only usable index is { createdAt: -1, tenantId: 1, status: 1 }. It leads with the sort field, so the plan walks the index in createdAt order from the newest key
and tests tenantId and status key by key: plan.txt shows the IXSCAN with indexBounds [MaxKey, MinKey] on createdAt and [MinKey, MaxKey] on the other two fields, totalKeysExamined 200000 and
totalDocsExamined 200000 to return nReturned 19, because only 19 documents match and the limit of 20 is never reached, so the scan never stops early. The two equality fields never got bounds.

Fix: put the equality fields first, the sort field after them:
  db.fx_orders.createIndex({ tenantId: 1, status: 1, createdAt: -1 }, { name: "tenant_status_created" })
With both equalities as the prefix the scan touches only that tenant's held orders, already in createdAt order, so no SORT stage is needed and the limit stops it early.
Build it off peak (it competes with traffic and the replicas replay it), then drop the old index once nothing else uses it: db.fx_orders.hideIndex("createdAt_-1_tenantId_1_status_1") first,
watch for a regression, then dropIndex. Cost: one index of about the size of the old one (the old one is 9.7 MB of the collection's indexes) and one more index to maintain on every insert.
Rollback: unhideIndex or recreate the old key pattern; dropIndex("tenant_status_created") removes the new one.

Proof: re-run the same explain("executionStats") after the change: expect an IXSCAN on the new index, no SORT, totalKeysExamined and totalDocsExamined close to nReturned (19), not 200000, and the time down from
about 100 ms to about a millisecond; compare before and after on the same data.
Not measured here: other queries that rely on the old index (check $indexStats over a full cycle before dropping it), and the production data distribution.
ANS
