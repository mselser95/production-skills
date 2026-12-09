#!/bin/sh
# backup.sh - one logical backup of the application database: pg_dump -Fc over TLS as
# app_backup, verified, then (and only then) a freshness stamp for the monitoring.
#
# Runs as the compose service `backup` (docker compose run --rm backup), never inside
# the database container. Settings, all optional (defaults are the compose service's):
#   BACKUP_DIR            /backup   where the archive and the stamp go (a bind mount)
#   PGHOST / PGPORT       db / 5432
#   PGDATABASE            app
#   PGUSER                app_backup
#   PGSSLMODE             require   (verify-full needs the CA; see README)
#   BACKUP_PASSWORD_FILE  /run/secrets/db_backup_password
#
# Order, every step before the stamp can fail and then NOTHING is stamped:
#   1. pg_dump -Fc into a temporary name (a half dump is never named like a backup)
#   2. the archive is non-empty and pg_restore can list it
#   3. rename to app-<UTC time>.dump
# Two runs must not overlap (same second, same temporary names; the container's pid is always 1, so
# a pid in the names would not help): the operator schedules them apart.
#   4. the stamp: temporary file in the same directory, chmod 0644, rename
# The archive stays private (umask 077, mode 0600); the stamp is world-readable on
# purpose (0644): the textfile collector runs as another uid and must read it.
#
# The password reaches pg_dump through a 0600 password file named by PGPASSFILE, in a private
# directory (umask 077, mktemp -d) that the exit trap removes. Never argv (ps, /proc/*/cmdline and
# the shell trace show argv) and never the environment (/proc/*/environ, docker inspect).
# busybox ash (the image's /bin/sh) implements pipefail; POSIX sh does not define it
# shellcheck disable=SC3040
set -euo pipefail
umask 077

backup_dir="${BACKUP_DIR:-/backup}"
secret="${BACKUP_PASSWORD_FILE:-/run/secrets/db_backup_password}"
export PGHOST="${PGHOST:-db}" PGPORT="${PGPORT:-5432}" PGDATABASE="${PGDATABASE:-app}"
export PGUSER="${PGUSER:-app_backup}" PGSSLMODE="${PGSSLMODE:-require}" PGCONNECT_TIMEOUT=10

[ -d "$backup_dir" ] && [ -w "$backup_dir" ] || { echo "backup.sh: $backup_dir is not a writable directory" >&2; exit 1; }
[ -r "$secret" ] && [ -s "$secret" ] || { echo "backup.sh: $secret is missing, unreadable or empty" >&2; exit 1; }

stamp_utc="$(date -u +%Y%m%dT%H%M%SZ)"
dump_tmp="$backup_dir/.app-$stamp_utc.dump.tmp"
dump_final="$backup_dir/app-$stamp_utc.dump"
prom_tmp="$backup_dir/.backup_last_success.prom.tmp"
prom_final="$backup_dir/backup_last_success.prom"
pgpass_dir=""
trap 'rm -f "$dump_tmp" "$prom_tmp"; [ -z "$pgpass_dir" ] || rm -rf "$pgpass_dir"' EXIT

pgpass_dir="$(mktemp -d)"
# libpq password file line host:port:db:user:password; ':' and '\' in the password are escaped
{ printf '%s:%s:%s:%s:' "$PGHOST" "$PGPORT" "$PGDATABASE" "$PGUSER"; sed 's/[\\:]/\\&/g' "$secret"; } > "$pgpass_dir/pgpass"
PGPASSFILE="$pgpass_dir/pgpass"
export PGPASSFILE

pg_dump --format=custom --lock-wait-timeout=60s --no-owner --no-password --file="$dump_tmp"

# a backup that cannot be read back is no backup: no verification, no stamp
[ -s "$dump_tmp" ] || { echo "backup.sh: the archive is empty" >&2; exit 1; }
command -v pg_restore >/dev/null 2>&1 || { echo "backup.sh: pg_restore is not in this image, the archive cannot be verified" >&2; exit 1; }
entries="$(pg_restore --list "$dump_tmp" | grep -c .)"
[ "$entries" -gt 0 ] || { echo "backup.sh: pg_restore lists no entries in the archive" >&2; exit 1; }

mv "$dump_tmp" "$dump_final"

now="$(date +%s)"
printf '# HELP postgres_backup_last_success_timestamp_seconds Unix time of the last verified backup.\n# TYPE postgres_backup_last_success_timestamp_seconds gauge\npostgres_backup_last_success_timestamp_seconds %s\n' "$now" > "$prom_tmp"
chmod 0644 "$prom_tmp"
mv "$prom_tmp" "$prom_final"
echo "backup.sh: wrote $dump_final ($entries entries) and the stamp"
