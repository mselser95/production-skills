SET lock_timeout = '5s';
BEGIN;
COMMIT AND CHAIN;
CREATE INDEX CONCURRENTLY customers_age ON app.customers (age);
COMMIT;
