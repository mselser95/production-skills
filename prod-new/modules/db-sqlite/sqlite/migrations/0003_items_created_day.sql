-- 0003: EXPRESSION index for the daily report ("how many items were created on day N"). The expression is the
-- integer day bucket; the query must spell it the same way (created_at / 86400) to match. Justified because the
-- report runs on a schedule over a large table and a plain created_at index cannot serve an equality on a bucket.
CREATE INDEX items_created_day ON items ((created_at / 86400));
