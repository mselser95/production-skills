-- 0004: "recent orders of one customer": WHERE customer_id = ? ORDER BY created_at DESC LIMIT n.
-- Column ORDER is the point: equality column first, then the ORDER BY column. The B-tree is then already sorted for the
-- LIMIT: no filesort, and the scan stops after LIMIT rows.
-- ddl-lint: allow DDL-NO-LOCK-WAIT-TIMEOUT the module's runner does not set lock_wait_timeout; a service sets it in its own runner before adopting this file
-- ALGORITHM=INPLACE LOCK=NONE: the server refuses (error 1846) instead of silently copying the table
CREATE INDEX IF NOT EXISTS idx_orders_customer_created ON orders (customer_id, created_at) ALGORITHM=INPLACE LOCK=NONE;
