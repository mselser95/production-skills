-- 0004: index on a LOW-cardinality column, used only together with the full partition key (see queries/orders_open.cql).
CREATE INDEX IF NOT EXISTS orders_status_idx ON app.orders_by_customer_month (status);
