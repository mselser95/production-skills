SET SESSION lock_wait_timeout = 5;
CREATE INDEX idx_o_s ON orders (status);
