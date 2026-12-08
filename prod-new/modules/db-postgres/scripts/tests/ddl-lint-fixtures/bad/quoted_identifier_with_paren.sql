-- a quoted name that holds a parenthesis must not swallow the next action
SET lock_timeout = '5s';
ALTER TABLE app.customers ADD COLUMN "x(" int, ALTER COLUMN age TYPE bigint;
