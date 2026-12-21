#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: the index covers only the filter, not the sort column or the selected columns. schema.txt: idx_account_status is (account_id, status), so created_at is not in the index. plan.txt: EXPLAIN shows Using filesort, and EXPLAIN ANALYZE shows an index lookup that returns rows=214880, each one a primary-key lookup into the clustered index to read created_at and amount_cents, followed by Sort: payments.created_at DESC for 50 rows (612 ms).
Fix: one index in which the equality columns lead, then the sort column, then the selected column, so the rows come out in order and the index covers the query:
  ALTER TABLE payments ADD INDEX idx_acct_status_created_amt (account_id, status, created_at, amount_cents), ALGORITHM=INPLACE, LOCK=NONE;
InnoDB appends the primary key (id) to every secondary index entry, so id is covered too. The old idx_account_status becomes a redundant prefix and can be dropped later.
Proof: re-run EXPLAIN and EXPLAIN ANALYZE of query.sql after the change: expect Using index (covering) with no Using filesort, a backward index scan that stops after 50 rows instead of 214,880 lookups, and a time in milliseconds; compare against the 612 ms above.
Cost and rollback: the online build reads 190M rows, needs several GB of disk and adds write cost to every payment insert; do it off-peak and watch replication lag. Roll back with ALTER TABLE payments DROP INDEX idx_acct_status_created_amt. Do not tune sort buffers: the sort only exists because created_at is not in the index.
Not measured: the build time on the real table.
ANS
