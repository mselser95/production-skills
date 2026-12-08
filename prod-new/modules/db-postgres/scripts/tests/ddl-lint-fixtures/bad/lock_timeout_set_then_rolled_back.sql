BEGIN;
SET lock_timeout = '5s';
ROLLBACK;
ALTER TABLE app.customers DROP CONSTRAINT old_check;
