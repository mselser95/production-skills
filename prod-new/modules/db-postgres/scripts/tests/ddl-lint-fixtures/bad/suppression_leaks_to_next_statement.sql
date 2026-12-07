SET lock_timeout = '5s';
SELECT 1; -- ddl-lint: allow drop-without-ack this covers the SELECT on its own line only
DROP TABLE app.old_things;
