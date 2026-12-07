#!/usr/bin/env bash
# backup.sh - HOT physical backup with mariadb-backup while the server runs (compose service `backup`, profile
# backup). Connects as the `backup` account over the shared unix socket; reads the data directory read-only;
# writes a prepared (restorable) copy under BACKUP_DIR, which must not exist yet.
set -euo pipefail
# shellcheck source=/dev/null
. /bootstrap/lib.sh
dir=${BACKUP_DIR:-/backup/full}
[ ! -e "$dir" ] || { echo "REFUSE: $dir already exists" >&2; exit 1; }
cnf=$(mktemp); trap 'rm -f "$cnf"' EXIT
mk_cnf "$cnf" backup /run/secrets/mysql_backup_password socket
mariadb-backup --defaults-extra-file="$cnf" --backup --datadir=/var/lib/mysql --target-dir="$dir"
mariadb-backup --defaults-extra-file="$cnf" --prepare --target-dir="$dir"
echo "backup ready in $dir"
