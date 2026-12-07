-- every statement here is the safe form; comments mention CREATE INDEX ON t (a) and DROP TABLE t and must not matter
SET lock_timeout = '5s';
CREATE TABLE app.orders (id bigint PRIMARY KEY, note text NOT NULL);
CREATE INDEX orders_note ON app.orders (note);
ALTER TABLE app.orders ADD CONSTRAINT orders_chk CHECK (id > 0);
ALTER TABLE app.customers ADD COLUMN age int NOT NULL DEFAULT 0;
ALTER TABLE app.customers ADD CONSTRAINT cust_fk FOREIGN KEY (age) REFERENCES app.ages (id) NOT VALID;
ALTER TABLE app.customers VALIDATE CONSTRAINT cust_fk;
CREATE INDEX CONCURRENTLY customers_age ON app.customers (age);
-- ddl-lint: allow drop-without-ack the table was emptied and unreferenced in release 41
DROP TABLE app.old_things;
SELECT 'DROP TABLE x; CREATE INDEX i ON t (a)';
