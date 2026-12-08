CREATE INDEX IF NOT EXISTS orders_status_created_ix ON orders (status, created_at);
