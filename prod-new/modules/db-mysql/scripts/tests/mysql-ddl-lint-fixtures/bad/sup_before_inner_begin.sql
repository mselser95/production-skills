-- ddl-lint: allow ROUTINE-RUNS-DDL the procedure drops a scratch table
DELIMITER //
CREATE PROCEDURE p() SQL SECURITY INVOKER
BEGIN
IF 1 = 1 THEN
-- ddl-lint: allow DROP-WITHOUT-ACK the allow sits before the inner block
BEGIN
DROP TABLE tmp_x;
END;
END IF;
END//
DELIMITER ;
