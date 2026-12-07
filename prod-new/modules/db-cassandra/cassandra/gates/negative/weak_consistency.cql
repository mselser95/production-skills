-- query: weak_consistency
-- expect: consistency
-- consistency: ANY
-- bind: 3f2c1b6e-0000-4000-8000-000000000001
SELECT email FROM app.customers_by_id WHERE customer_id = ? LIMIT 1;
