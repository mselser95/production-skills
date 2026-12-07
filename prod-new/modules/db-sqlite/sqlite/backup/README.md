# backup/

- `backup.sh SRC DEST` - online backup through SQLite's backup API. Readers and the writer keep working; the copy is
  one consistent snapshot. The script then runs `integrity_check` on the copy and records row counts.
- `restore-drill.sh BACKUP` - restores into a temp file, runs `integrity_check` and `foreign_key_check`, compares row counts.
- `VACUUM INTO 'file'` is the other safe way (it also compacts, and it needs 3.27 or newer); the backup API is used here
  because it does not rebuild the database and can be paused.

## Why `cp` is wrong

A WAL-mode database is not one file. Committed data may live only in `db-wal` until a checkpoint moves it into the main
file, so copying `app.db` alone loses recent commits, and copying the three files one after another can capture them at
different instants, which no reader can reconcile. Even a copy that looks complete is not a snapshot if a writer was
active. The backup API reads under a read transaction and sees one point in time. `scripts/sqlite-live.sh` measures
what a `cp` of a live database yields under write load and prints the counts of each outcome. Across runs it was sometimes an
old or empty snapshot and sometimes a file that FAILS `integrity_check` (a copy can be corrupt, not only stale); the mix changes from
run to run, which is the point: a method that sometimes yields a broken file is not a backup, and a copy that passes is still not current.

## Off-host durability

A backup file on the same disk protects against a bad deploy, not against losing the host. Ship the backup files to
another failure domain, and if the loss window of one backup interval is too long, continuous replication tools that
ship the WAL frames to object storage exist; they run beside the application and need no change to the schema. They
are an option, not a dependency of this module: evaluate one against your recovery point objective, and run the same
restore drill against what it produces.
