SET lock_timeout = '5s';
-- a leading comment must not hide the statement that follows it
/* nor must a block comment */
CREATE INDEX customers_age ON app.customers (age);
