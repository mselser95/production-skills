#!/usr/bin/env python3
"""collect.py DB [--integrity]: Prometheus text-format metrics for a SQLite file, standard library only.

SQLite has no server and so no exporter; run this from cron or a node-exporter textfile-collector hook and write its
output to a `.prom` file. The database is opened with a `file:` URI and mode=ro: the collector CANNOT create or modify
it, so a wrong or deleted path yields `sqlite_up 0`, never an empty new file. It does not run wal_checkpoint (that
needs write access and is the application's job); the WAL size comes from the filesystem.
Exit code: 0 whenever metrics were printed (including sqlite_up 0, so the textfile still says the database is down),
2 on bad usage. `--integrity` also runs PRAGMA quick_check and, when it returns ok, touches DB.integrity (a separate
file, the only thing this script writes) which drives SqliteIntegrityStale. DB.backup-stamp (a unix time written by
backup/backup.sh after a successful backup) drives SqliteBackupStale. The busy/locked error counters are the
application's to emit (observability/required-metrics.txt)."""
import os, sqlite3, sys, time
from urllib.parse import quote

args = [a for a in sys.argv[1:] if not a.startswith("--")]
if len(args) != 1 or any(a not in ("--integrity",) for a in sys.argv[1:] if a.startswith("--")):
    print("usage: collect.py DB [--integrity]", file=sys.stderr); sys.exit(2)
db = args[0]
out = []
def g(name, value, help_):
    out.append("# HELP %s %s\n# TYPE %s gauge\n%s %s" % (name, help_, name, name, value))
page_count = page_size = free = uv = 0; up = 0
try:
    c = sqlite3.connect("file:%s?mode=ro" % quote(os.path.abspath(db)), uri=True, timeout=5)
    c.execute("PRAGMA busy_timeout = 5000")
    page_count = c.execute("PRAGMA page_count").fetchone()[0]
    page_size = c.execute("PRAGMA page_size").fetchone()[0]
    free = c.execute("PRAGMA freelist_count").fetchone()[0]
    uv = c.execute("PRAGMA user_version").fetchone()[0]
    if "--integrity" in sys.argv and [r[0] for r in c.execute("PRAGMA quick_check")] == ["ok"]:
        open(db + ".integrity", "w").close()
    up = 1
except sqlite3.Error:
    pass
def mtime(p): return int(os.path.getmtime(p)) if os.path.exists(p) else 0
def stamp(p):
    try: return int(open(p).read().strip())
    except (OSError, ValueError): return 0
g("sqlite_up", up, "1 when the collector could open the database read-only")
g("sqlite_collect_timestamp_seconds", int(time.time()), "unix time this collection ran")
g("sqlite_db_size_bytes", os.path.getsize(db) if os.path.exists(db) else 0, "size of the main database file")
g("sqlite_wal_size_bytes", os.path.getsize(db + "-wal") if os.path.exists(db + "-wal") else 0, "size of the -wal file")
g("sqlite_page_count", page_count, "pages in the database file")
g("sqlite_freelist_count", free, "unused pages inside the database file")
g("sqlite_schema_version", uv, "PRAGMA user_version")
g("sqlite_integrity_check_last_success_timestamp_seconds", mtime(db + ".integrity"), "unix time of the last good integrity check, 0 if never")
g("sqlite_backup_last_success_timestamp_seconds", stamp(db + ".backup-stamp"), "unix time of the last successful backup, 0 if never")
st = os.statvfs(os.path.dirname(os.path.abspath(db)))
g("sqlite_disk_free_bytes", st.f_bavail * st.f_frsize, "free bytes of the filesystem holding the database")
g("sqlite_disk_total_bytes", st.f_blocks * st.f_frsize, "size of the filesystem holding the database")
print("\n".join(out))
