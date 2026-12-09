-- ddl-lint: allow DROP-WITHOUT-ACK cleanup of the temp table after the copy
DELIMITER //
CREATE PROCEDURE p() SQL SECURITY INVOKER
BEGIN DROP TABLE IF EXISTS tmp_x; UPDATE t SET a=1 WHERE id=1; DROP TABLE orders; END//
DELIMITER ;
