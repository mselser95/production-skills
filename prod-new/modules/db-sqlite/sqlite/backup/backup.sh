#!/usr/bin/env bash
# backup.sh SRC_DB DEST_FILE - consistent online backup of a live database with the SQLite online backup API
# (Python's Connection.backup). Safe while other connections read and write. NEVER copy the file of a live WAL
# database with cp/rsync/cat: see README.md. Writes DEST_FILE (via a temp name, then rename), DEST_FILE.counts (row counts taken from the SOURCE inside the same
# read transaction as the copy, and checked equal to the copy) and SRC.backup-stamp (unix time of success).
set -euo pipefail
[ "$#" -eq 2 ] || { echo "usage: backup.sh SRC_DB DEST_FILE" >&2; exit 2; }
[ -f "$1" ] || { echo "backup: no such database: $1" >&2; exit 2; }
exec python3 -I -B - "$1" "$2" <<'PY'
import json, os, sqlite3, sys, time
src, dst = sys.argv[1], sys.argv[2]
tmp = dst + ".partial"
if os.path.exists(tmp): os.remove(tmp)
def counts(conn):
    names = [r[0] for r in conn.execute("SELECT name FROM sqlite_schema WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY 1")]
    return {t: conn.execute('SELECT count(*) FROM "%s"' % t).fetchone()[0] for t in names}
s = sqlite3.connect("file:%s?mode=ro" % src, uri=True, timeout=30, isolation_level=None)
d = sqlite3.connect(tmp)
s.execute("BEGIN")                   # one read transaction: the source counts and the page copy are the same snapshot
want = counts(s)
s.backup(d)                          # pages=-1: a single step
s.execute("COMMIT")
ic = [r[0] for r in d.execute("PRAGMA integrity_check")]
if ic != ["ok"]:
    sys.exit("backup: the copy failed integrity_check: %s" % ic[:3])
have = counts(d)
if have != want:
    sys.exit("backup: the copy is not the source snapshot: source %s copy %s" % (want, have))
d.close(); s.close()
os.replace(tmp, dst)
json.dump(want, open(dst + ".counts", "w"), sort_keys=True)
stamp = src + ".backup-stamp"        # freshness: read by observability/collect.py
open(stamp + ".tmp", "w").write(str(int(time.time())))
os.replace(stamp + ".tmp", stamp)
print("backup ok: %s %s" % (dst, json.dumps(want, sort_keys=True)))
PY
