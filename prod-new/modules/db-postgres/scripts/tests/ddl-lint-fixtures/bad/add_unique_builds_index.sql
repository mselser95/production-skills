SET lock_timeout = '5s';
ALTER TABLE app.customers ADD CONSTRAINT cust_email_key UNIQUE (email);
