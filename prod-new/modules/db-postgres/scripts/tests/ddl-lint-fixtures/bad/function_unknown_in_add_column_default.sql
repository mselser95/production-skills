SET lock_timeout = '2s';
ALTER TABLE app.customers ADD COLUMN c int DEFAULT my_volatile();
