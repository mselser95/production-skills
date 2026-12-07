-- 0001: customers. One statement per file, idempotent. Money elsewhere is DECIMAL (exact), never FLOAT.
-- Time is DATETIME(6) in UTC. The collation is spelled out: a bare utf8mb4 would take the server's
-- character_set_collations mapping (utf8mb4_uca1400_ai_ci on this version); utf8mb4_unicode_ci is chosen on purpose
-- because it is the same on every 10.x/11.x/12.x server, so a dump restores to the same ordering anywhere.
CREATE TABLE IF NOT EXISTS customers (
  id         BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  email      VARCHAR(254)    NOT NULL,
  name       VARCHAR(200)    NOT NULL,
  created_at DATETIME(6)     NOT NULL DEFAULT UTC_TIMESTAMP(6),
  PRIMARY KEY (id),
  UNIQUE KEY uq_customers_email (email),
  CONSTRAINT ck_customers_email CHECK (email LIKE '%_@_%')
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
