SET SESSION lock_wait_timeout = 5;
CREATE TABLE orders_copy AS SELECT * FROM orders;
