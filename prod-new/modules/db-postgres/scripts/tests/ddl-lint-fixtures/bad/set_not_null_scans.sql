SET lock_timeout = '5s';
ALTER TABLE app.customers ALTER COLUMN email SET NOT NULL;
