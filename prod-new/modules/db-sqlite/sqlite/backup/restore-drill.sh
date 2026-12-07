#!/usr/bin/env bash
# restore-drill.sh BACKUP_FILE - prove a backup restores: load it into a temp file with the backup API, run
# integrity_check and foreign_key_check, and compare every table's row count of the RESTORED file with
# BACKUP_FILE.counts, which backup.sh took from the live SOURCE in the same read transaction as the copy. Exit 0 only if all hold. Run it on a schedule, a backup never restored is a hope.
set -euo pipefail
if [ "$#" -ne 1 ] || [ ! -f "$1" ]; then echo "usage: restore-drill.sh BACKUP_FILE" >&2; exit 2; fi
[ -f "$1.counts" ] || { echo "restore-drill: missing $1.counts" >&2; exit 1; }
T=$(mktemp -d "${TMPDIR:-/tmp}/restore-drill.XXXXXX"); trap 'rm -rf "$T"' EXIT
python3 -I -B - "$1" "$T/restored.db" <<'PY'
import json, sqlite3, sys
bk, out = sys.argv[1], sys.argv[2]
s = sqlite3.connect("file:%s?mode=ro" % bk, uri=True); d = sqlite3.connect(out)
s.backup(d); s.close()
ic = [r[0] for r in d.execute("PRAGMA integrity_check")]
if ic != ["ok"]: sys.exit("restore-drill: integrity_check: %s" % ic[:3])
fk = d.execute("PRAGMA foreign_key_check").fetchall()
if fk: sys.exit("restore-drill: foreign_key_check found %d violation(s)" % len(fk))
want = json.load(open(bk + ".counts"))
have = {t: d.execute('SELECT count(*) FROM "%s"' % t).fetchone()[0] for t in want}
if have != want: sys.exit("restore-drill: row counts differ: want %s have %s" % (want, have))
print("restore drill ok: %s" % json.dumps(have, sort_keys=True))
PY
