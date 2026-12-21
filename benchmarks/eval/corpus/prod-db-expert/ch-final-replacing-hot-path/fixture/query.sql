SELECT order_id, status, total
FROM shop.orders FINAL
WHERE account_id = 4417 AND status = 'open';
