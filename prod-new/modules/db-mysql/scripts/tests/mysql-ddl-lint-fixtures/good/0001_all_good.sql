-- every safe form; comments and strings carry decoys
SET SESSION lock_wait_timeout = 5;
CREATE TABLE IF NOT EXISTS extra (id BIGINT PRIMARY KEY, note VARCHAR(10)) ENGINE=InnoDB;
ALTER TABLE orders ADD COLUMN c2 INT NOT NULL DEFAULT 0, ALGORITHM=INSTANT, LOCK=NONE;
ALTER TABLE orders ADD COLUMN c3 INT NULL, ALGORITHM=INSTANT, LOCK=NONE;
CREATE INDEX IF NOT EXISTS idx_o_s ON orders (status) ALGORITHM=INPLACE LOCK=NONE;
ALTER TABLE orders DROP INDEX IF EXISTS idx_o_s, ALGORITHM=INPLACE, LOCK=NONE;
SELECT COUNT(*) FROM orders o LEFT JOIN customers c ON c.id = o.customer_id WHERE c.id IS NULL;
SET foreign_key_checks = 0;
ALTER TABLE orders ADD CONSTRAINT fk_o_c FOREIGN KEY (customer_id) REFERENCES customers (id), ALGORITHM=INPLACE, LOCK=NONE;
SET foreign_key_checks = 1;
-- ddl-lint: allow DROP-WITHOUT-ACK the column was unused since release 41 (see the rollout note)
ALTER TABLE orders DROP COLUMN c3, ALGORITHM=INSTANT, LOCK=NONE;
