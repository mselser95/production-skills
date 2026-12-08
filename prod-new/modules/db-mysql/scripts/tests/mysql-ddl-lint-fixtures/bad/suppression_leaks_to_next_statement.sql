SET SESSION lock_wait_timeout = 5;
DROP TABLE a_old; -- ddl-lint: allow DROP-WITHOUT-ACK retired in the previous release
DROP TABLE orders;
