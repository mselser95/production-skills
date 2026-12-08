SET lock_timeout = '2s';
BEGIN;
ALTER TABLE app.customers ADD CONSTRAINT age_pos CHECK (age > 0) NOT VALID;
ALTER TABLE app.customers VALIDATE CONSTRAINT age_pos;
COMMIT;
