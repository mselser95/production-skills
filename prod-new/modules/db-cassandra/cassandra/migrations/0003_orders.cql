-- 0003: "recent orders of one customer in one month". Partition (customer_id, month) bounds the partition to one month of
-- one customer's orders (month is a 'YYYY-MM' bucket); newest first via CLUSTERING ORDER BY. status is low cardinality
-- (open/paid/shipped/cancelled) and is only ever filtered INSIDE a partition, so a secondary index on it never fans out.
-- ttl-reviewed: orders_by_customer_month are the financial record, kept for the legal retention period; the retention job archives and deletes them
CREATE TABLE IF NOT EXISTS app.orders_by_customer_month (
  customer_id uuid,
  month text,
  created_at timestamp,
  order_id uuid,
  status text,
  total decimal,
  PRIMARY KEY ((customer_id, month), created_at, order_id)
) WITH CLUSTERING ORDER BY (created_at DESC, order_id ASC)
  AND compaction = {'class': 'SizeTieredCompactionStrategy'}
  AND comment = 'orders of one customer per month, newest first; STCS because orders are updated (status) and never expire, TWCS needs TTL-expiring append-only rows';
