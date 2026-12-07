#!/usr/bin/env bash
# backup.sh - native ClickHouse backup (compose service `backup`, profile backup): BACKUP DATABASE app TO Disk('backups', NAME.zip)
# as the `backup` account over verified TLS. The server writes the archive to ITS disk `backups` (declared in config.d); the name
# must not exist yet. ASYNC is not used: the statement returns when the backup finished, and a failure is a non-zero exit.
# Usage: BACKUP_NAME=... is NOT read from the environment; pass the name as the first argument (docker compose run --rm backup NAME).
set -euo pipefail
# shellcheck source=/dev/null
. /bootstrap/lib.sh
name=${1:?usage: backup.sh NAME (letters, digits, _ and -)}
[[ $name =~ ^[A-Za-z0-9_-]{1,64}$ ]] || { echo "REFUSE: backup name must match [A-Za-z0-9_-]{1,64}" >&2; exit 1; }
cnf=$(mktemp); trap 'rm -f "$cnf"' EXIT
mk_cnf "$cnf" backup /run/secrets/ch_backup_password tcp
clickhouse-client --config-file "$cnf" -q "BACKUP DATABASE app TO Disk('backups', '${name}.zip') SETTINGS id = '${name}'"
echo "backup ${name}.zip written to disk backups"
