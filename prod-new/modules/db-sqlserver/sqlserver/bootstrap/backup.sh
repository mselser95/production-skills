#!/usr/bin/env bash
# backup.sh [NAME] - full backup of database app as app_backup (db_backupoperator only): checksummed and compressed, written by the
# server into its data directory. NAME is [a-z0-9_]{1,40}. The file is on the SAME volume: a smoke test, not a disaster-recovery copy.
set -euo pipefail
n=${1:-app_full}
[[ $n =~ ^[a-z0-9_]{1,40}$ ]] || { echo "backup: bad name" >&2; exit 2; }
BAK=$n; export BAK
exec bash /bootstrap/sql.sh app_backup -Q "BACKUP DATABASE app TO DISK = N'/var/opt/mssql/data/\$(BAK).bak' WITH CHECKSUM, COMPRESSION, INIT"
