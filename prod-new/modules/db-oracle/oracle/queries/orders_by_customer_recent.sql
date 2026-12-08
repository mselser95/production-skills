-- The hot read path: a customer's newest orders. A BIND variable (:customer_id), never a literal in the text: a literal makes one cursor per value
-- (a hard parse each, the shared pool fills with near-duplicates; oracle-live.sh counts them). Served by orders_customer_created_ix (migration 0004).
SELECT o.id, o.status, o.total, o.created_at
  FROM orders o
 WHERE o.customer_id = :customer_id
 ORDER BY o.created_at DESC
 FETCH FIRST 20 ROWS ONLY;
