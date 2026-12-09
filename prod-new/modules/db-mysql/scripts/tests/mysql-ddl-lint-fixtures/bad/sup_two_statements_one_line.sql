-- ddl-lint: allow ROUTINE-RUNS-DDL the procedure drops two scratch tables
DELIMITER //
CREATE PROCEDURE p() SQL SECURITY INVOKER
BEGIN
-- ddl-lint: allow DROP-WITHOUT-ACK cleanup of the first scratch table
DROP TABLE tmp_x; DROP TABLE orders;
END//
DELIMITER ;
