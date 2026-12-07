SET lock_timeout = '5s';
/* nested /* comments */ DROP TABLE app.t; */
CREATE UNIQUE INDEX CONCURRENTLY cust_email_idx ON app.customers (email);
ALTER TABLE app.customers ADD CONSTRAINT cust_email_key UNIQUE USING INDEX cust_email_idx;
-- ddl-lint: allow set-not-null-scans a validated CHECK (email IS NOT NULL) exists since release 40
ALTER TABLE app.customers ALTER COLUMN email SET NOT NULL;
ALTER TABLE app.customers DROP COLUMN legacy; -- ddl-lint: allow drop-without-ack column unused since release 38
SELECT E'it\'s; fine';
