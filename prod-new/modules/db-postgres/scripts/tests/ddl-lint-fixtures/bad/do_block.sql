SET lock_timeout = '5s';
DO $$ BEGIN EXECUTE 'DROP TABLE app.customers'; END $$;
