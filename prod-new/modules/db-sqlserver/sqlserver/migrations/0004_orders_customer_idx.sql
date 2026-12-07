SET XACT_ABORT ON;
CREATE NONCLUSTERED INDEX ix_orders_customer_created ON app.orders (customer_id, created_at DESC) INCLUDE (status, total_amount);
