-- a `$` is a legal identifier character: the table name must not end the match
SET lock_timeout = '5s';
ALTER TABLE app.cust$old ALTER COLUMN age TYPE bigint;
