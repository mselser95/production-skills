-- ledger.sql - run once by init.sh as ch_admin, BEFORE the roles (the ledger account's table grants need the tables to exist).
-- Two databases: `app` (what migrations may create in) and `app_meta` (the ledger; no migration account may touch it).
CREATE DATABASE IF NOT EXISTS app;
CREATE DATABASE IF NOT EXISTS app_meta;
-- Append-only ledger: a version gets a 'started' row, then an 'applied' row. A version whose highest state is 'started' is DIRTY.
CREATE TABLE IF NOT EXISTS app_meta.schema_migrations
(
    version UInt32,
    name    String,
    checksum FixedString(64),
    state   Enum8('started' = 1, 'applied' = 2),
    at      DateTime64(6, 'UTC') DEFAULT now64(6)
)
ENGINE = MergeTree
ORDER BY (version, state);
