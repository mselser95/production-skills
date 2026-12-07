-- pragmas.sql - the canonical per-connection pragma set. The single source: scripts/sqlite-check.sh reads it,
-- bootstrap/migrate.py and scripts/sqlite-live.sh apply it, CLIENT.md explains each line (one "### name" heading each).
-- Format, one statement per line: PRAGMA name = value;   (comments start with --)
-- Order matters: busy_timeout FIRST (journal_mode itself needs a lock on a contended open and fails at once without it),
-- then journal_mode (it persists in the file); foreign_keys must run outside any transaction.
PRAGMA busy_timeout = 5000;
PRAGMA journal_mode = WAL;
PRAGMA synchronous = NORMAL;
PRAGMA foreign_keys = ON;
PRAGMA temp_store = MEMORY;
PRAGMA cache_size = -20000;
PRAGMA mmap_size = 268435456;
PRAGMA wal_autocheckpoint = 1000;
PRAGMA journal_size_limit = 67108864;
PRAGMA trusted_schema = OFF;
PRAGMA secure_delete = FAST;
