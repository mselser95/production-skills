-- 10-roles.sql - the accounts, LEAST PRIVILEGE. Run by init.sh as root over the unix socket.
-- init.sh puts the escaped passwords in user variables @pw_<name> before this file; no password is in this file.
-- Idempotent: DROP root@%, CREATE IF NOT EXISTS (unusable placeholder hash), set the real password through a
-- prepared ALTER USER with QUOTE(), then REVOKE ALL and re-GRANT. Not logged to the binary log (init.sh sets it).
-- No application account has SUPER, FILE, GRANT OPTION, ALL PRIVILEGES or any global privilege.
-- Per-account statement time limit (MariaDB: ALTER USER ... WITH MAX_STATEMENT_TIME <seconds>; a statement that runs
-- longer is aborted with error 1969): app_rw 30 s, app_ro 60 s (reports), monitor 10 s, app_migrator
-- 3600 s (DDL and backfills legitimately run long, so it keeps a LONGER limit, never a shorter one). app_ledger and backup
-- have NONE: app_ledger holds the migration lock with GET_LOCK + SLEEP(3600) (a limit would release it mid-run) and
-- mariadb-backup holds long statements by design. Pinned by scripts/mysql-check.sh (ROLE).
-- The image creates root@'%' when it is given a root password: drop it, root is for the unix socket only.
DROP USER IF EXISTS 'root'@'%';
CREATE DATABASE IF NOT EXISTS `app` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- app_migrator: DDL on the app schema only (no privilege on app_meta). SELECT/INSERT/UPDATE are for data backfills.
CREATE USER IF NOT EXISTS 'app_migrator'@'%' IDENTIFIED BY PASSWORD '*0000000000000000000000000000000000000000' REQUIRE SSL;
SET @q = CONCAT('ALTER USER ''app_migrator''@''%'' IDENTIFIED BY ', QUOTE(@pw_migrator));
PREPARE s FROM @q;
EXECUTE s;
DEALLOCATE PREPARE s;
ALTER USER 'app_migrator'@'%' REQUIRE SSL WITH MAX_STATEMENT_TIME 3600;
REVOKE ALL PRIVILEGES, GRANT OPTION FROM 'app_migrator'@'%';
GRANT CREATE, ALTER, DROP, INDEX, REFERENCES, SELECT, INSERT, UPDATE ON `app`.* TO 'app_migrator'@'%';

-- app_ledger: the migration runner's ledger account. It can read, add and flip rows of ONE table in app_meta and
-- touches nothing else; migration statements run as app_migrator, which has no privilege on app_meta.
CREATE USER IF NOT EXISTS 'app_ledger'@'%' IDENTIFIED BY PASSWORD '*0000000000000000000000000000000000000000' REQUIRE SSL;
SET @q = CONCAT('ALTER USER ''app_ledger''@''%'' IDENTIFIED BY ', QUOTE(@pw_ledger));
PREPARE s FROM @q;
EXECUTE s;
DEALLOCATE PREPARE s;
ALTER USER 'app_ledger'@'%' REQUIRE SSL;
REVOKE ALL PRIVILEGES, GRANT OPTION FROM 'app_ledger'@'%';
GRANT SELECT, INSERT, UPDATE ON `app_meta`.`schema_migrations` TO 'app_ledger'@'%';

-- app_rw: data manipulation only. It cannot change the schema.
CREATE USER IF NOT EXISTS 'app_rw'@'%' IDENTIFIED BY PASSWORD '*0000000000000000000000000000000000000000' REQUIRE SSL;
SET @q = CONCAT('ALTER USER ''app_rw''@''%'' IDENTIFIED BY ', QUOTE(@pw_app_rw));
PREPARE s FROM @q;
EXECUTE s;
DEALLOCATE PREPARE s;
ALTER USER 'app_rw'@'%' REQUIRE SSL WITH MAX_STATEMENT_TIME 30;
REVOKE ALL PRIVILEGES, GRANT OPTION FROM 'app_rw'@'%';
GRANT SELECT, INSERT, UPDATE, DELETE ON `app`.* TO 'app_rw'@'%';

-- app_ro: reports and read replicas of the application.
CREATE USER IF NOT EXISTS 'app_ro'@'%' IDENTIFIED BY PASSWORD '*0000000000000000000000000000000000000000' REQUIRE SSL;
SET @q = CONCAT('ALTER USER ''app_ro''@''%'' IDENTIFIED BY ', QUOTE(@pw_app_ro));
PREPARE s FROM @q;
EXECUTE s;
DEALLOCATE PREPARE s;
ALTER USER 'app_ro'@'%' REQUIRE SSL WITH MAX_STATEMENT_TIME 60;
REVOKE ALL PRIVILEGES, GRANT OPTION FROM 'app_ro'@'%';
GRANT SELECT ON `app`.* TO 'app_ro'@'%';

-- monitor: what the exporter needs and nothing on application data. PROCESS and REPLICATION CLIENT are the
-- documented minimum; SLAVE MONITOR feeds the replication collector on MariaDB; performance_schema is read-only.
CREATE USER IF NOT EXISTS 'monitor'@'%' IDENTIFIED BY PASSWORD '*0000000000000000000000000000000000000000' REQUIRE SSL;
SET @q = CONCAT('ALTER USER ''monitor''@''%'' IDENTIFIED BY ', QUOTE(@pw_monitor));
PREPARE s FROM @q;
EXECUTE s;
DEALLOCATE PREPARE s;
ALTER USER 'monitor'@'%' REQUIRE SSL WITH MAX_USER_CONNECTIONS 3 MAX_STATEMENT_TIME 10;
REVOKE ALL PRIVILEGES, GRANT OPTION FROM 'monitor'@'%';
GRANT PROCESS, REPLICATION CLIENT, SLAVE MONITOR ON *.* TO 'monitor'@'%';
GRANT SELECT ON `performance_schema`.* TO 'monitor'@'%';

-- backup: mariadb-backup over the unix socket of the same host only (a socket is not TLS, so no REQUIRE SSL, and
-- the account cannot log in from the network). The documented minimum for a hot backup.
CREATE USER IF NOT EXISTS 'backup'@'localhost' IDENTIFIED BY PASSWORD '*0000000000000000000000000000000000000000';
SET @q = CONCAT('ALTER USER ''backup''@''localhost'' IDENTIFIED BY ', QUOTE(@pw_backup));
PREPARE s FROM @q;
EXECUTE s;
DEALLOCATE PREPARE s;
REVOKE ALL PRIVILEGES, GRANT OPTION FROM 'backup'@'localhost';
GRANT RELOAD, PROCESS, LOCK TABLES, BINLOG MONITOR ON *.* TO 'backup'@'localhost';
FLUSH PRIVILEGES;
