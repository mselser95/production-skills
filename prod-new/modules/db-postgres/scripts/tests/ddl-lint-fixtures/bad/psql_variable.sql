-- a :variable outside quotes is rewritten by psql before the server sees the text
SET lock_timeout = '5s';
ALTER TABLE app.customers ALTER COLUMN age TYPE :newtype;
