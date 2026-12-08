SET SESSION lock_wait_timeout = 5;
CREATE TRIGGER trg_o BEFORE INSERT ON orders FOR EACH ROW SET NEW.status = 'x';
