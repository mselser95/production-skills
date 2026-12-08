SET lock_timeout = '5s';
CREATE INDEX CONCURRENTLY customers_age ON app.customers (age);
