SET lock_timeout = '5s';
ALTER TABLE app.customers ADD CONSTRAINT cust_fk FOREIGN KEY (age) REFERENCES app.ages (id);
