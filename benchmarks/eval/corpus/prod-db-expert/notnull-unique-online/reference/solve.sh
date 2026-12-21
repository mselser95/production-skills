#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
The draft is unsafe on a 410 GB live table: SET NOT NULL scans the whole table while holding ACCESS EXCLUSIVE, and ADD CONSTRAINT UNIQUE builds its index under a lock that blocks writes, both inside one transaction. Checkout and the 2,500 inserts per second would stall for the whole scan and build.

Ordered replacement, one statement per step (none of them in a transaction block where CONCURRENTLY is used):
  0. SET lock_timeout = '3s';   -- in each DDL session, retry on failure, so a waiting DDL never corks the table
  1. CREATE UNIQUE INDEX CONCURRENTLY payments_external_ref_key ON billing.payments (external_ref);
     Cost: reads and writes continue; two table scans and extra disk and IO; cannot run in a transaction; if it fails it leaves an INVALID index: check pg_index.indisvalid, DROP INDEX CONCURRENTLY it and retry.
     Note: a unique index lets many NULLs through, which is why step 2 is needed. Before it, the old v38 jobs can still insert NULL: upgrade them first, or run this outside their 01:00-03:00 window and re-check for NULLs right before validation.
  2. ALTER TABLE billing.payments ADD CONSTRAINT payments_external_ref_not_null CHECK (external_ref IS NOT NULL) NOT VALID;
     Cost: a brief lock only; new writes are checked at once, existing rows are not scanned.
  3. ALTER TABLE billing.payments VALIDATE CONSTRAINT payments_external_ref_not_null;
     Cost: a full scan, but it takes only SHARE UPDATE EXCLUSIVE, so reads and writes go on. It fails if a NULL appeared: fix those rows and rerun.
  4. ALTER TABLE billing.payments ADD CONSTRAINT payments_external_ref_key UNIQUE USING INDEX payments_external_ref_key;
     Cost: metadata only, a brief ACCESS EXCLUSIVE lock; reuses the built index.
  5. ALTER TABLE billing.payments ALTER COLUMN external_ref SET NOT NULL;
     Cost: PostgreSQL skips the table scan because the validated CHECK already proves it, so the lock is brief.
  6. ALTER TABLE billing.payments DROP CONSTRAINT payments_external_ref_not_null;   -- optional cleanup
Checks: after step 1 select indisvalid from pg_index; after step 3 the VALIDATE returning is the proof; after step 5 \d shows not null; confirm with SELECT count(*) WHERE external_ref IS NULL is 0.
Rollback: before step 5 drop the CHECK and the index (DROP INDEX CONCURRENTLY); afterwards ALTER COLUMN external_ref DROP NOT NULL and DROP CONSTRAINT payments_external_ref_key are both quick.
ANS
