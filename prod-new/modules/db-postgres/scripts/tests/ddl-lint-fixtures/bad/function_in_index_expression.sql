SET lock_timeout = '2s';
CREATE INDEX CONCURRENTLY customers_f ON app.customers (app.slow(age));
