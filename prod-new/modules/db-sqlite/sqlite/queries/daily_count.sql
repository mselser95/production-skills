-- scheduled report: items created on one UTC day (expression index items_created_day)
SELECT count(*) FROM items WHERE created_at / 86400 = :day;
