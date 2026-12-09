SET lock_timeout = '5s';
ALTER TABLE app.customers ADD CONSTRAINT no_overlap EXCLUDE USING gist (during WITH &&);
