SET SESSION lock_wait_timeout = 5;
-- ddl-lint: allow EXEC-COMMENT reproducing a dump header on purpose
/*! SELECT 1; */ DROP TABLE orders;
