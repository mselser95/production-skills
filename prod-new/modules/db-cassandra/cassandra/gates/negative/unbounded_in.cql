-- query: unbounded_in
-- expect: unbounded_in
-- consistency: LOCAL_QUORUM
-- bind: 'a'
SELECT email FROM app.customers_by_id WHERE customer_id IN ? LIMIT 10;
