SET lock_timeout = '2s';
ALTER TABLE app.customers ADD CONSTRAINT c_ok CHECK (pg_read_file('/x') <> '') NOT VALID;
