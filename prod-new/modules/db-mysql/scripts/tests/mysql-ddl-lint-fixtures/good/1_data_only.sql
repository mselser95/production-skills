UPDATE orders SET status = 'paid' WHERE status = 'pending' AND id < 1000;
DELETE FROM orders WHERE id < 10 LIMIT 5;
INSERT INTO orders_audit (id) SELECT id FROM orders WHERE id < 10;
