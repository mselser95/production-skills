-- query: no_limit
-- expect: limit
-- consistency: LOCAL_QUORUM
-- bind: 3f2c1b6e-0000-4000-8000-000000000001, '2026-12'
SELECT order_id FROM app.orders_by_customer_month WHERE customer_id = ? AND month = ?;
