SET lock_timeout = '5s';
BEGIN;
CREATE INDEX CONCURRENTLY customers_age ON app.customers (age);
COMMIT;
