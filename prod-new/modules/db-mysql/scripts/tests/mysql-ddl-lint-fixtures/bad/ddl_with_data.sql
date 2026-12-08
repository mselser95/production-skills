SET SESSION lock_wait_timeout = 5;
ALTER TABLE orders ADD COLUMN y INT NULL, ALGORITHM=INSTANT, LOCK=NONE;
UPDATE orders SET status = 'x' WHERE id = 1;
