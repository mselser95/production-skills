SET XACT_ABORT ON;
GO
CREATE VIEW app.customer_order_totals AS SELECT o.customer_id AS customer_id, COUNT(*) AS order_count, SUM(o.total_amount) AS total_amount FROM app.orders AS o GROUP BY o.customer_id;
