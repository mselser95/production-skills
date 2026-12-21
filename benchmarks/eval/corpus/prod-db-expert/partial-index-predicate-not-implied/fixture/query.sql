SELECT id, total FROM shop.orders
WHERE customer_id = 90210 AND status <> 'closed';
