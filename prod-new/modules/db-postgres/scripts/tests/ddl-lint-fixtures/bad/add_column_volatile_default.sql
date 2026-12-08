SET lock_timeout = '5s';
ALTER TABLE app.customers ADD COLUMN ref uuid DEFAULT gen_random_uuid();
