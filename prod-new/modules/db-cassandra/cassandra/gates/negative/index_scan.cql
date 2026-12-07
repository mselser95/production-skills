-- query: index_scan
-- expect: index_without_partition
-- consistency: LOCAL_QUORUM
-- bind: 'open'
SELECT order_id FROM app.orders_by_customer_month WHERE status = ? LIMIT 10;
