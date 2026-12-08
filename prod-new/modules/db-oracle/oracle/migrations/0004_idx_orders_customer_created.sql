-- Oracle does NOT index a foreign key for you: without this a delete on customers locks orders and the join scans.
CREATE INDEX IF NOT EXISTS orders_customer_created_ix ON orders (customer_id, created_at);
