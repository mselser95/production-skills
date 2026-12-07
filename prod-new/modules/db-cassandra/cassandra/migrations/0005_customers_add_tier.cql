-- 0005: additive change only (ALTER ... ADD). Dropping or renaming a column goes through the destructive lane.
ALTER TABLE app.customers_by_id ADD tier text;
