SET SESSION lock_wait_timeout = 5;
-- ddl-lint: allow UNRECOGNISED-ALTER the table is small and quiet
ALTER TABLE orders FORCE, ALGORITHM=INPLACE, LOCK=NONE;
