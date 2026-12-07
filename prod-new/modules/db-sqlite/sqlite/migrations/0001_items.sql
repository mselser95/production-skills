-- 0001: the item catalogue. Same sample domain as db-mongo (items: sku, qty, createdAt).
-- Money is integer minor units (cents) plus an ISO currency code: never REAL. Time is integer epoch seconds, UTC.
CREATE TABLE items (
  id          INTEGER PRIMARY KEY,                              -- alias of the rowid: no second index, no extra lookup
  sku         TEXT    NOT NULL CHECK (length(sku) BETWEEN 1 AND 64),
  qty         INTEGER NOT NULL CHECK (qty >= 0),
  price_minor INTEGER NOT NULL CHECK (price_minor >= 0),
  currency    TEXT    NOT NULL CHECK (length(currency) = 3 AND currency = upper(currency)),
  created_at  INTEGER NOT NULL CHECK (created_at > 0)           -- epoch seconds, UTC
) STRICT;

-- The natural key. Lookup by sku is the hottest read.
CREATE UNIQUE INDEX items_sku_uq ON items (sku);

-- PARTIAL index: "newest items we can still sell". Out-of-stock rows are most of a mature catalogue and are never
-- read by this query, so leaving them out keeps the index small and the writes to sold-out rows cheaper.
-- The query must repeat the exact predicate (qty > 0) or the planner cannot use it.
CREATE INDEX items_instock_created ON items (created_at DESC) WHERE qty > 0;
