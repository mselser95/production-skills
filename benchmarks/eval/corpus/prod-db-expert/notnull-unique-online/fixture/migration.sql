-- 2026-12-18 draft: payments.external_ref becomes required and unique
BEGIN;
ALTER TABLE billing.payments ALTER COLUMN external_ref SET NOT NULL;
ALTER TABLE billing.payments ADD CONSTRAINT payments_external_ref_key UNIQUE (external_ref);
COMMIT;
