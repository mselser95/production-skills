-- ledger.sql - the migrations ledger, created by init.sh as root BEFORE the accounts. It lives in its OWN schema:
-- only the ledger account (SELECT, INSERT, UPDATE on this one table) can write it, never the account that runs the
-- migration statements, so a migration file cannot forge, edit or drop the ledger.
-- state: a row is written 'started' BEFORE a file runs and flipped to 'applied' after it. A 'started' row that
-- survives is a dirty migration: DDL commits implicitly, so the file may be half done (migrate.sh stops on it).
CREATE DATABASE IF NOT EXISTS app_meta CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE TABLE IF NOT EXISTS app_meta.schema_migrations (
  version    INT UNSIGNED NOT NULL,
  name       VARCHAR(128) NOT NULL,
  checksum   CHAR(64)     NOT NULL,
  state      ENUM('started', 'applied') NOT NULL,
  started_at DATETIME(6)  NOT NULL DEFAULT UTC_TIMESTAMP(6),
  applied_at DATETIME(6)  NULL,
  PRIMARY KEY (version)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
