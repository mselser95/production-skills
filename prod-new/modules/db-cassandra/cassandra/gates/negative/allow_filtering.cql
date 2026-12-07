-- query: allow_filtering
-- expect: allow_filtering
-- consistency: LOCAL_QUORUM
-- bind: 3f2c1b6e-0000-4000-8000-000000000001
SELECT email FROM app.customers_by_id WHERE customer_id = ? AND name = 'x' LIMIT 1 ALLOW FILTERING;
