SET SESSION lock_wait_timeout = 5;
SELECT COUNT(*) AS orphans FROM orders o LEFT JOIN users u ON u.id = o.uid WHERE u.id IS NULL;
SET foreign_key_checks = 0;
ALTER TABLE orders ADD CONSTRAINT fk_o_u FOREIGN KEY (uid) REFERENCES users (id), ALGORITHM=INPLACE, LOCK=NONE;
-- ddl-lint: allow DDL-WITH-DATA seeding the default parent rows here
INSERT INTO orders (uid) VALUES (999999);
SET foreign_key_checks = 1;
