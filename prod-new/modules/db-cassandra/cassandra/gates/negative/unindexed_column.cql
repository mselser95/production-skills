-- query: unindexed_column
-- expect: unindexed
-- consistency: LOCAL_QUORUM
-- bind: 3f2c1b6e-0000-4000-8000-000000000001
SELECT order_id FROM app.customers_by_id WHERE customer_id = ? AND email = 'x' LIMIT 1;
