#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Cause: the delete itself is fast (0.072 ms by primary key). The time is in the foreign-key check: plan.txt shows "Trigger for constraint invoices_customer_fk: time=8213.640 calls=1" of a total Execution Time of 8213.912 ms,
while notes_customer_fk takes 0.118 ms. To prove no invoice references the customer PostgreSQL runs a lookup on the referencing column invoices.customer_id, and that column has no index (only invoices_pkey and invoices_issued_at_idx exist),
so it sequentially scans all 38 GB / 140 million rows on every customer delete. notes has an index on customer_id, which is why it is instant. An index on the referenced customers.id is irrelevant (it is the primary key already).

Fix:
  CREATE INDEX CONCURRENTLY invoices_customer_id_idx ON crm.invoices (customer_id);
Cost: a longer build with no write lock, extra disk (a few GB) and write amplification on invoices inserts; cannot run in a transaction and a failed build leaves an INVALID index to drop and retry. It also speeds joins by customer.
Proof: re-run EXPLAIN (ANALYZE, BUFFERS) on the same delete and compare: the invoices_customer_fk trigger time should fall from 8213 ms to under a millisecond, with buffers in the single digits.
Rollback: DROP INDEX CONCURRENTLY crm.invoices_customer_id_idx; no data changes.
Not measured: the build time and the index size on this table.
ANS
