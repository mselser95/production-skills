# SQLite runbook

Every alert in `alerts/sqlite.rules.yml` links to the heading of the same name below. There is no server to connect
to: all commands run on the host that owns the file, as the application's user. `DB` is the database path.
Metrics come from `observability/collect.py`; the busy and locked counters come from the application.

## SqliteCollectorDown
`sqlite_up == 0`: the collector could not open the file or run its pragmas. The schema version
(`sqlite_schema_version`) is also exported here so a deploy that ran a migration is visible.
First: `ls -l DB DB-wal DB-shm` (exists, owner, mode); `df -h $(dirname DB)`; `python3 sqlite/observability/collect.py DB`.
Fix: restore permissions or the mount (a database on a container volume that was not mounted is a fresh empty file elsewhere);
if the file is corrupt, restore with `backup/restore-drill.sh` proven backups, never delete `-wal` by hand: it holds commits.

A cause that is easy to miss: the collector opens the file read-only, and a read-only connection to a WAL database still needs to create
or write the `-shm` file next to it. If the directory is read-only for the collector's user (a read-only mount, a different owner, a
container with a read-only root) and no `-shm` exists yet, the open fails and `sqlite_up` is 0 although the database is healthy and the
application is writing. Check `ls -ld $(dirname DB)`, `ls -l DB-shm`, and `id`; fix by running the collector as the application's user
or by giving it a writable directory it shares with the application. (Not a corruption: `PRAGMA integrity_check` as the owner is fine.)

## SqliteWalGrowing
The WAL stays above 256 MiB: checkpoints cannot finish because a reader holds an old snapshot (a long read transaction, a
leaked cursor, a stuck backup). `sqlite_wal_size_bytes` flat-lining high while commits continue shows it.
First: `ls -l DB-wal`; `python3 sqlite/observability/collect.py DB | grep wal_size`; find the long reader in the application
(`lsof DB` lists the processes that hold the file open).
Fix: end the stuck reader (close its cursor or restart the process), then `sqlite3 DB 'PRAGMA wal_checkpoint(TRUNCATE)'`
(or the same through Python). `journal_size_limit` shrinks the file only after a checkpoint completes.

## SqliteFreelistBloat
Over 30 % of the pages are free after large deletes: the file is bigger than its data and every full scan reads it.
First: `python3 sqlite/observability/collect.py DB | grep -E 'page_count|freelist'`; `df -h`.
Fix: needs free disk of roughly the database size. Run `VACUUM INTO '/path/new.db'` on a quiet moment, verify it
(`PRAGMA integrity_check` on the new file), swap it in during a stop, or run `PRAGMA incremental_vacuum` if the file was
created with `auto_vacuum=INCREMENTAL`. A plain `VACUUM` rewrites the file under an exclusive writer lock.

## SqliteIntegrityStale
No good `PRAGMA quick_check` stamp for 7 days: nobody runs the check, or it fails. Silent corruption is found only by looking.
First: `ls -l DB.integrity`; `python3 sqlite/observability/collect.py DB --integrity`; `sqlite3 DB 'PRAGMA integrity_check'`.
Fix: schedule `collect.py --integrity` (daily is plenty). If the check fails, stop writes, restore the latest backup that
passes `backup/restore-drill.sh`, and find the cause (a `cp` of a live file, a network filesystem, a disk fault) before resuming.

## SqliteBusyErrors
The application sees SQLITE_BUSY after `busy_timeout` already waited, over 1 per 10 s for 10 minutes (`app_sqlite_busy_errors_total`;
`app_sqlite_locked_errors_total` counts the SQLITE_LOCKED sibling, which means two connections inside one process share a cache).
First: check the code path for deferred transactions that read and then write (they must start with `BEGIN IMMEDIATE`, see `CLIENT.md`);
`lsof DB` to see whether a second process (a report, a shell) holds the file; look at write transaction duration in the app.
Fix: `BEGIN IMMEDIATE` for every write, one write connection, shorter write transactions (no network call inside one),
move the batch job out of the busy window. Raising `busy_timeout` hides queueing and does not fix the upgrade case.

## SqliteDiskNearlyFull
Under 10 % free on the filesystem of the database (`sqlite_disk_free_bytes`, `sqlite_disk_total_bytes`). A full disk fails every commit.
First: `df -h $(dirname DB)`; `du -sh DB* backups/` (compare with `sqlite_db_size_bytes`); `ls -l DB-wal`.
Fix: delete old backups (after checking a newer one passed the restore drill), fix a stuck checkpoint (`SqliteWalGrowing`), reclaim
free pages (`SqliteFreelistBloat`), or grow the volume. Do not delete `DB-wal` or `DB-shm`.

## SqliteCollectorStale
No fresh `sqlite_collect_timestamp_seconds` for 10 minutes, or the series is gone: the cron job or textfile hook that runs
`collect.py` is dead, so every other alert here is blind (this alert is the one that cannot rely on `sqlite_up`).
First: `ls -l` the `.prom` file the collector writes and compare its mtime with `date`; run `python3 sqlite/observability/collect.py DB`
by hand (exit 0 and a `sqlite_up` line expected; exit 2 is a usage error); check the scheduler (`crontab -l`, `systemctl status <timer>`).
Fix: repair the schedule or the path argument. The collector opens the database read-only and never creates it: a wrong path
shows as `sqlite_up 0`, not as a new empty file.

## SqliteBackupStale
The last successful backup (`sqlite_backup_last_success_timestamp_seconds`, from `DB.backup-stamp`) is older than 36 hours, or
there is none. The stamp is written only after `backup.sh` copied the database, checked the copy and recorded its row counts.
First: `cat DB.backup-stamp; date +%s`; run `bash sqlite/backup/backup.sh DB /path/to/dest.db` by hand and read its error;
`df -h` on the destination.
Fix: repair the schedule or free space, then run `bash sqlite/backup/restore-drill.sh /path/to/dest.db` on the new file: a backup
that was never restored is not proven. Move a copy off the host.
