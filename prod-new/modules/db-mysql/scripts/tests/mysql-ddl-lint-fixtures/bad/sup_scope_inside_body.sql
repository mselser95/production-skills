SET SESSION lock_wait_timeout = 5;
-- ddl-lint: allow ROUTINE-RUNS-DDL the procedure drops the scratch table
DELIMITER //
CREATE PROCEDURE p() SQL SECURITY INVOKER
BEGIN
-- ddl-lint: allow DROP-WITHOUT-ACK cleanup of the temp table after the copy
DROP TABLE IF EXISTS tmp_x;
UPDATE t SET a=1 WHERE id=1;
DROP TABLE orders;
END//
DELIMITER ;
