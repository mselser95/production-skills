SET lock_timeout = '5s';
CREATE FUNCTION app.drop_it() RETURNS void LANGUAGE plpgsql AS $$ BEGIN EXECUTE 'DROP TABLE app.customers'; END $$;
