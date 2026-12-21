#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: the join compares two columns of different character sets, so MySQL converts the indexed column of orders and cannot use its index. schema.txt: customers.email is utf8mb4 / utf8mb4_0900_ai_ci, orders.customer_email is utf8mb3 / utf8mb3_general_ci. SHOW WARNINGS in plan.txt shows the rewritten condition convert(`shop`.`o`.`customer_email` using utf8mb4) = `c`.`email`: the function wraps the indexed column, so idx_customer_email is not usable. possible_keys and key are NULL, and orders is read with type ALL (48,613,000 rows, hash join, 94.3 s).
Fix, cheapest without touching the 31 GB table: convert the other side so the indexed column stays bare:
  ... JOIN orders o ON o.customer_email = CONVERT(c.email USING utf8mb3) ...
This is correct while emails hold only characters inside utf8mb3. The durable fix is to give the column the same charset and collation as customers.email, as an online schema change (gh-ost or pt-online-schema-change; a plain ALTER of this table rebuilds it with ALGORITHM=COPY):
  ALTER TABLE orders MODIFY customer_email VARCHAR(254) CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci NOT NULL;
Proof: re-run EXPLAIN of query.sql and SHOW WARNINGS: expect type ref on orders with key idx_customer_email and rows in the tens, and no convert( around customer_email; compare the elapsed time (94.3 s before).
Cost and rollback: the CONVERT rewrite is a code change only, rolled back by reverting the query; the MODIFY copies 31 GB and needs that much free disk plus replication lag headroom, and a rollback is the reverse ALTER. An extra index would not help, and FORCE INDEX would not either: the conversion is what blocks the index.
Not measured: how many emails contain characters outside utf8mb3.
ANS
