#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: skip(900000) is not an index seek. plan.txt: the IXSCAN starts at the top of the tenant's range and the SKIP stage sits above a FETCH, so the server walks and fetches every skipped entry and throws it away: totalKeysExamined 900020 and totalDocsExamined 900020 to return nReturned 20 (executionTimeMillis 4210), while page 1 examines 20 and takes 3 ms. The cost grows linearly with the page number.
Fix: keyset pagination on the same index, using the last document of the previous page; _id breaks the createdAt ties that stats.txt warns about:
  db.audit_events.find({ tenantId: 7, $or: [ { createdAt: { $lt: lastCreatedAt } }, { createdAt: lastCreatedAt, _id: { $lt: lastId } } ] }).sort({ createdAt: -1, _id: -1 }).limit(20)
The IXSCAN then seeks straight to the position after the last document, so every page examines about 20 keys.
Proof: re-run explain("executionStats") on a deep page with the new query and compare: expect totalKeysExamined and totalDocsExamined of about 20, nReturned 20 and a few milliseconds, the same as page 1; also check that paging through a small tenant returns exactly the same documents in the same order as the skip version.
Cost and rollback: no index change and no data change, since tenantId_1_createdAt_-1__id_-1 already matches the filter and the sort; the cost is an API change: clients send a cursor (createdAt and _id) instead of a page number, so they lose random access to page N. Roll back by serving skip again for small page numbers. Do not hide the symptom with a timeout or a bigger cache.
Not measured: the timing on production hardware.
ANS
