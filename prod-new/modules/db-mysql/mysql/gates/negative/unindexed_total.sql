-- negative control: no index on total, so this MUST fail the plan gate
SELECT id FROM orders WHERE total > 100 ORDER BY total;
