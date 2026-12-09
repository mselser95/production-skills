-- "Customers" and customers are two tables: the index is on an EXISTING one
SET lock_timeout = '5s';
CREATE TABLE app."Customers" (id int);
CREATE INDEX customers_age ON app.customers (age);
