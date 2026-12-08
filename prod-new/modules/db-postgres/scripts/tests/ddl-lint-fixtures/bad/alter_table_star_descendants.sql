-- `*` after the table name (descendants) must not hide the action
SET lock_timeout = '5s';
ALTER TABLE app.customers * ALTER COLUMN age TYPE bigint;
