#!/usr/bin/env bash
# backup.sh - inside the mongo-backup service (profile "backup"), as user `backup` (built-in backup role, nothing else).
#   backup.sh backup ID     mongodump --oplog of the whole set into /backups/ID.archive.gz, then the freshness metric
# The metric file is written ONLY after the dump exited 0 and the archive is non-empty. A restore is proven by a drill
# into a scratch instance (RUNBOOK.md "Backup and restore"), never by this script. Copy /backups off the host.
set -euo pipefail
S=/run/secrets
OUT=${BACKUP_DIR:-/backups}
case ${1:-} in
backup)
  id=${2:?usage: backup.sh backup ID}; [[ $id =~ ^[A-Za-z0-9_-]+$ ]] || { echo "bad id" >&2; exit 2; }
  umask 077
  cfg=$(mktemp /tmp/mongodump.XXXXXX)   # the password goes through a 0600 --config file on tmpfs, never argv
  trap 'rm -f "$cfg"' EXIT
  pw=$(cat "$S/mongo_backup_password"); pw=${pw//\'/\'\'}   # YAML single-quoted scalar, ' doubled: #, ": ", " and \ survive; a newline in a password would not
  printf "password: '%s'\n" "$pw" > "$cfg"
  mongodump --config "$cfg" --host mongo:27017 --ssl --sslCAFile "$S/mongo_ca" --authenticationDatabase admin -u backup \
    --oplog --gzip --archive="$OUT/$id.archive.gz.part"
  [ -s "$OUT/$id.archive.gz.part" ] || { echo "backup: empty archive" >&2; exit 1; }
  mv "$OUT/$id.archive.gz.part" "$OUT/$id.archive.gz"
  printf 'mongo_backup_last_success_timestamp_seconds %s\n' "$(date +%s)" > "$OUT/backup_last_success.prom.tmp"
  chmod 0644 "$OUT/backup_last_success.prom.tmp"   # umask 077 keeps the archive private; the stamp must be readable by the textfile collector
  mv "$OUT/backup_last_success.prom.tmp" "$OUT/backup_last_success.prom"
  echo "backup $id: $(wc -c < "$OUT/$id.archive.gz") bytes";;
*) echo "usage: backup.sh backup ID" >&2; exit 2;;
esac
