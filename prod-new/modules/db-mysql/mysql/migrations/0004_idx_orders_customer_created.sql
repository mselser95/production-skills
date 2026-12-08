-- 0004: "recent orders of one customer": WHERE customer_id = ? ORDER BY created_at DESC LIMIT n.
-- Column ORDER is the point: equality column first, then the ORDER BY column. The B-tree is then already sorted for the
-- LIMIT: no filesort, and the scan stops after LIMIT rows.
-- ALGORITHM=INPLACE LOCK=NONE: the server refuses (error 1846) instead of silently copying the table; lock_wait_timeout is bounded by conf/10-hardening.cnf (10 s)
CREATE INDEX IF NOT EXISTS idx_orders_customer_created ON orders (customer_id, created_at) ALGORITHM=INPLACE LOCK=NONE;
