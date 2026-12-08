SET SESSION lock_wait_timeout = 5;
SELECT COUNT(*) FROM invoices orders LEFT JOIN customers c ON c.id = orders.customer_id WHERE c.id IS NULL;
SET foreign_key_checks = 0;
ALTER TABLE orders ADD CONSTRAINT fk_o_c FOREIGN KEY (customer_id) REFERENCES customers (id), ALGORITHM=INPLACE, LOCK=NONE;
SET foreign_key_checks = 1;
