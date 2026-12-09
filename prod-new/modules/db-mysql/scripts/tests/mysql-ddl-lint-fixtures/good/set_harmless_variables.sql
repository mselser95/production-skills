SET SESSION lock_wait_timeout = 5;
SET foreign_key_checks = 1;
SET @@session.autocommit = 1;
SET @x = 1, @sql_mode = 2;
SET `foreign_key_checks` = 1;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SET STATEMENT max_statement_time = 5 FOR SELECT 1;
SELECT @n := 1;
SELECT @@sql_mode;
