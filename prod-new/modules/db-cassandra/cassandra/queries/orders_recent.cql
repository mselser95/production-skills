-- query: orders_recent
-- consistency: LOCAL_QUORUM
-- bind: 3f2c1b6e-0000-4000-8000-000000000001, '2026-12'
SELECT created_at, order_id, status, total FROM app.orders_by_customer_month WHERE customer_id = ? AND month = ? LIMIT 50;
