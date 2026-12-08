BEGIN;
SET LOCAL lock_timeout = '5s';
COMMIT;
ALTER TABLE app.customers DROP CONSTRAINT old_check;
