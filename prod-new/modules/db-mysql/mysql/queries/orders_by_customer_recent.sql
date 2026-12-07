-- hot path: the customer's latest orders (account page)
SELECT id, status, total, created_at FROM orders WHERE customer_id = :customer_id ORDER BY created_at DESC LIMIT 20;
