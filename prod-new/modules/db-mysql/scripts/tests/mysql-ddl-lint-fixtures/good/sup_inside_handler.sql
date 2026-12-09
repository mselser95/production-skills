-- ddl-lint: allow ROUTINE-RUNS-DDL the handler drops a scratch table
DELIMITER //
CREATE PROCEDURE p() SQL SECURITY INVOKER
BEGIN
DECLARE EXIT HANDLER FOR SQLEXCEPTION
-- ddl-lint: allow DROP-WITHOUT-ACK the handler cleans up the scratch table
DROP TABLE IF EXISTS tmp_x;
SELECT 1;
END//
DELIMITER ;
