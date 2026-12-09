SET SESSION lock_wait_timeout = 5;
-- ddl-lint: allow DROP-WITHOUT-ACK the table was retired last release
SET STATEMENT max_statement_time=5 FOR DROP TABLE a_old;
