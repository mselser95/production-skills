-- 0005: "oldest pending orders" (the work queue): WHERE status = ? ORDER BY created_at LIMIT n. Same rule: equality first, then order.
-- Lines of one order and the customer lookup are served by the primary key and uq_customers_email.
-- ddl-lint: allow DDL-NO-LOCK-WAIT-TIMEOUT the module's runner does not set lock_wait_timeout; a service sets it in its own runner before adopting this file
-- ALGORITHM=INPLACE LOCK=NONE: the server refuses (error 1846) instead of silently copying the table
CREATE INDEX IF NOT EXISTS idx_orders_status_created ON orders (status, created_at) ALGORITHM=INPLACE LOCK=NONE;
