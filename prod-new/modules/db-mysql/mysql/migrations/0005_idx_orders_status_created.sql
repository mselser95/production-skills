-- 0005: "oldest pending orders" (the work queue): WHERE status = ? ORDER BY created_at LIMIT n. Same rule: equality first, then order.
-- Lines of one order and the customer lookup are served by the primary key and uq_customers_email.
CREATE INDEX IF NOT EXISTS idx_orders_status_created ON orders (status, created_at);
