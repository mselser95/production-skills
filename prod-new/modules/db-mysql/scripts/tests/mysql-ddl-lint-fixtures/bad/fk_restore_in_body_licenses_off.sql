SET SESSION lock_wait_timeout = 5;
SELECT COUNT(*) AS orphans FROM orders o LEFT JOIN users u ON u.id = o.uid WHERE u.id IS NULL;
SET foreign_key_checks = 0;
ALTER TABLE orders ADD CONSTRAINT fk_o_u FOREIGN KEY (uid) REFERENCES users (id), ALGORITHM=INPLACE, LOCK=NONE;
DELIMITER //
CREATE PROCEDURE p() SQL SECURITY INVOKER BEGIN SET foreign_key_checks = 1; END//
DELIMITER ;
