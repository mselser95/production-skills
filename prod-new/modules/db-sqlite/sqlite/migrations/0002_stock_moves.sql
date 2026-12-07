-- 0002: the stock ledger, a child of items. Foreign keys are only enforced when the CONNECTION sets foreign_keys=ON
-- (pragmas.sql); the schema states the intent, CLIENT.md makes it real.
CREATE TABLE stock_moves (
  id       INTEGER PRIMARY KEY,
  item_id  INTEGER NOT NULL REFERENCES items (id) ON DELETE CASCADE,   -- a deleted item takes its history with it
  delta    INTEGER NOT NULL CHECK (delta <> 0),
  reason   TEXT    NOT NULL CHECK (reason IN ('receive', 'sale', 'adjust')),
  moved_at INTEGER NOT NULL CHECK (moved_at > 0)                       -- epoch seconds, UTC
) STRICT;

-- The child side of the foreign key MUST be indexed: without it every delete of an item scans the whole ledger,
-- and with foreign_keys=ON that scan happens inside the write transaction. Leading column = the FK column.
CREATE INDEX stock_moves_item_moved ON stock_moves (item_id, moved_at DESC);
