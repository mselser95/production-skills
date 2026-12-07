-- 0002: lookup by id (one partition = one row). Updated in place, so the default size-tiered strategy is fine here.
-- ttl-reviewed: customers_by_id kept until the owner deletes them (a reference table, no retention window)
CREATE TABLE IF NOT EXISTS app.customers_by_id (
  customer_id uuid PRIMARY KEY,
  email text,
  name text,
  created_at timestamp
) WITH compaction = {'class': 'SizeTieredCompactionStrategy'}
  AND comment = 'customer by id';
