SELECT c.id, o.id, o.total_cents
FROM customers c
JOIN orders o ON o.customer_email = c.email
WHERE c.segment = 'vip' AND o.placed_at >= '2026-12-01';
