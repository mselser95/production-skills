#!/usr/bin/env bash
# Host probe `sqlite-ci-behaviour`: exit 0 when THIS host's python3 sqlite behaves the way CI's runner does for the two engine behaviours the db-sqlite
# selftest parts pin, else exit 1 with the first mismatch on stderr. Behavioural, never a version string: the cases fail on a macOS sqlite 3.53 and on
# a Debian sqlite 3.40 and pass on CI's ubuntu runner, so no single version bound states it.
#   1. under a 16 MiB SQLITE_LIMIT_LENGTH, printf('%.*c', 900000000, 'x') yields NULL (some engines raise "string or blob too big": policy rows
#      r-printf-900mb-*);
#   2. the planner answers a join on a non-indexed column with `SEARCH ... USING AUTOMATIC` over the big table, not a SCAN of the driving
#      table (behaviour case plan-automatic-index-waived-by-scan-ok).
set -u
exec python3 -I -B - <<'PY'
import sqlite3, sys
c = sqlite3.connect(":memory:")
c.setlimit(sqlite3.SQLITE_LIMIT_LENGTH, 16 * 1024 * 1024)
try:
    v = c.execute("SELECT printf('%.*c', 900000000, 'x')").fetchone()[0]
except Exception as e:
    sys.exit("host-probe: printf over the length limit raises (%s) where CI's engine yields NULL" % e)
if v is not None:
    sys.exit("host-probe: printf over the length limit returned a value, not NULL")
c = sqlite3.connect(":memory:")
c.executescript("""CREATE TABLE items (id INTEGER PRIMARY KEY, sku TEXT NOT NULL, qty INTEGER NOT NULL, price_minor INTEGER NOT NULL, currency TEXT NOT NULL, created_at INTEGER NOT NULL) STRICT;
CREATE UNIQUE INDEX items_sku_uq ON items (sku);
CREATE TABLE stock_moves (id INTEGER PRIMARY KEY, item_id INTEGER NOT NULL, delta INTEGER NOT NULL, reason TEXT NOT NULL, moved_at INTEGER NOT NULL) STRICT;
CREATE INDEX stock_moves_item_moved ON stock_moves (item_id, moved_at DESC);""")
plan = " ; ".join(r[3] for r in c.execute("EXPLAIN QUERY PLAN SELECT i.id FROM items i JOIN stock_moves m ON m.reason = i.currency WHERE i.sku >= :sku", {"sku": "a"}))
if "SEARCH i USING" not in plan and "SEARCH items USING" not in plan:
    sys.exit("host-probe: the join plan is not a SEARCH over items_sku_uq driving an automatic index (%s)" % plan)
if "USING AUTOMATIC" not in plan:
    sys.exit("host-probe: no automatic index in the join plan (%s)" % plan)
PY
