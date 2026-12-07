-- query: customer_by_id
-- consistency: LOCAL_QUORUM
-- bind: 3f2c1b6e-0000-4000-8000-000000000001
SELECT customer_id, email, name, tier FROM app.customers_by_id WHERE customer_id = ? LIMIT 1;
