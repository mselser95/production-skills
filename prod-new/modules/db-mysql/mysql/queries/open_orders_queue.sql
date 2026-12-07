-- hot path: the oldest pending orders (worker queue; the real claim adds FOR UPDATE SKIP LOCKED, see CLIENT.md)
SELECT id, customer_id FROM orders WHERE status = 'pending' ORDER BY created_at LIMIT 50;
