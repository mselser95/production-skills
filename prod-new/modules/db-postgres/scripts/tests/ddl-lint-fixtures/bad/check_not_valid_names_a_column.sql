-- `NOT valid` here is an expression over a column called valid, not the NOT VALID clause
SET lock_timeout = '5s';
ALTER TABLE app.customers ADD CONSTRAINT c_ok CHECK (NOT valid);
