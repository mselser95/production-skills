SET SESSION lock_wait_timeout = 5;
INSERT INTO orders_audit SELECT id FROM orders;
