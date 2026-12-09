-- `$x$` inside an identifier is NOT a dollar quote in the server: both CREATE TABLE names end in it, the index between them is real
SET lock_timeout = '5s';
CREATE TABLE app.a$x$ (id int);
CREATE INDEX customers_age ON app.customers (age);
CREATE TABLE app.b$x$ (id int);
