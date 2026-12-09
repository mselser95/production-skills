SET lock_timeout = '5s';
RESET lock_timeout;
ALTER TABLE app.customers DROP CONSTRAINT old_check;
