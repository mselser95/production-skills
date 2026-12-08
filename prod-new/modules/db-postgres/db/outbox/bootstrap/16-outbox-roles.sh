#!/bin/sh
# Init hook of the outbox overlay (compose.outbox.yml): runs outbox-roles.sql with the relay role's password
# on STDIN (new + confirmation, as 10-roles.sh does for the base roles). Runs after 10-roles.sh and before
# 20-extensions.sql (the image runs initdb.d files in name order).
set -eu
secrets="${DB_SECRETS_DIR:-/run/secrets}"
f="$secrets/db_outbox_relay_password"
if [ ! -r "$f" ] || [ ! -s "$f" ]; then
  echo "16-outbox-roles.sh: $f is missing, unreadable or empty" >&2
  exit 1
fi
if [ "$(wc -l <"$f")" -gt 1 ]; then
  echo "16-outbox-roles.sh: $f has more than one line" >&2
  exit 1
fi
pw="$(cat "$f")"
printf '%s\n%s\n' "$pw" "$pw" | psql -X -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" \
  -f /bootstrap-outbox/outbox-roles.sql
