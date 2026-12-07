-- hot path: the newest orders of one customer; served by ix_orders_customer_created (seek, no sort). Explicit columns, no hints, READ COMMITTED
-- (row versioning, because READ_COMMITTED_SNAPSHOT is ON).
SELECT TOP (50) o.order_id, o.status, o.total_amount, o.created_at FROM app.orders AS o WHERE o.customer_id = @customer_id ORDER BY o.created_at DESC;
