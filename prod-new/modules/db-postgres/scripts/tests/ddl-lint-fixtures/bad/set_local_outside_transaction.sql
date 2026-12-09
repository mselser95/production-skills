-- SET LOCAL outside BEGIN does nothing (the server only warns)
SET LOCAL lock_timeout = '5s';
ALTER TABLE app.customers DROP CONSTRAINT old_check;
