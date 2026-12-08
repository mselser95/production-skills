SET SESSION lock_wait_timeout = 5;
-- ddl-lint: allow DROP-WITHOUT-ACK the staging table is rebuilt every release
DROP TABLE IF EXISTS staging_orders;
TRUNCATE TABLE staging_items; -- ddl-lint: allow TRUNCATE-WITHOUT-ACK staging data, re-created by the loader
