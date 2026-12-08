#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: app_old still owns objects and holds privileges, and a role cannot be dropped while anything depends on it. The error says so ("cannot be dropped because some objects depend on it") and lists them
per database: "owner of table orders" and "privileges for table notes" in shop, "1 object in database audit". objects.txt confirms: orders (shop) and events (audit, 3 rows) are owned by app_old and notes is a grant.
Dependencies live inside each database, and DROP ROLE sees all of them, but the cleanup statements act on the CURRENT database's objects (only shared objects, such as a database or tablespace the role owns, follow REASSIGN OWNED wherever it is run), so it has to run in every database listed, not only the one you are connected to.

Fix (hand the data to app_new first, then clear what is left, then drop):
  -- connected to shop
  REASSIGN OWNED BY app_old TO app_new;
  DROP OWNED BY app_old;
  -- connected to audit
  REASSIGN OWNED BY app_old TO app_new;
  DROP OWNED BY app_old;
  -- connected to postgres (any database)
  DROP ROLE app_old;
Order matters: REASSIGN OWNED moves the ownership of orders and events to app_new and keeps the rows; DROP OWNED then removes only what remains (the grant on notes). Never run DROP OWNED first: it DROPS the tables the role owns and the 3 audit rows with them.
There is no CASCADE form of DROP ROLE (it is a syntax error), and DROP ROLE alone just repeats the error.
Proof: re-run DROP ROLE app_old and expect success; before it, compare the owner of orders and events (pg_class.relowner or \dt) and the row count of events (3) before and after the change.
Cost: a catalog update per object, short locks on the owned tables, no table rewrite. Rollback: ownership can be reassigned back (REASSIGN OWNED BY app_new TO app_old) only until the role is dropped; recreating a dropped role and its grants needs the privileges recorded beforehand.
DROP OWNED also removes the role's default-privilege entries (ALTER DEFAULT PRIVILEGES) in the current database. Not measured: objects owned in a database not listed, and anything the application still does as app_old.
ANS
