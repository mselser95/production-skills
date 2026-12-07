#!/usr/bin/env bash
# One-shot bootstrap: administrator, sa disabled, database, ledger, roles and users, then the migrations as app_migrator.
set -uo pipefail
# shellcheck source=/dev/null
. /bootstrap/lib.sh
# shellcheck disable=SC2163  # the exported name is the variable the caller named
hexenv() { local v; v=$(cat "/run/secrets/$2"); printf -v "$1" '%s' "$(hex16le "$v")"; export "$1"; }
sq() { bash /bootstrap/sql.sh "$@"; }
if ! sq ops_admin -Q "SELECT 1" >/dev/null 2>&1; then
  hexenv OPS_ADMIN_HEX mssql_ops_admin_password
  sq --allow-sa --subst sa -i /bootstrap/05-admin.sql || { echo "init: creating ops_admin failed" >&2; exit 1; }
fi
hexenv MONITOR_HEX mssql_monitor_password
sq --subst ops_admin -i /bootstrap/10-server.sql || { echo "init: server settings failed" >&2; exit 1; }
sq ops_admin -d master -i /bootstrap/12-governor.sql || { echo "init: resource governor failed" >&2; exit 1; }
sq ops_admin -d msdb -i /bootstrap/15-msdb.sql || { echo "init: msdb grant failed" >&2; exit 1; }
sq ops_admin -i /bootstrap/20-database.sql || { echo "init: database failed" >&2; exit 1; }
sq ops_admin -d app -i /bootstrap/ledger.sql || { echo "init: ledger failed" >&2; exit 1; }
hexenv APP_RW_HEX mssql_app_rw_password; hexenv APP_RO_HEX mssql_app_ro_password
hexenv APP_MIGRATOR_HEX mssql_app_migrator_password; hexenv APP_BACKUP_HEX mssql_app_backup_password
sq --subst ops_admin -d app -i /bootstrap/30-roles.sql || { echo "init: roles failed" >&2; exit 1; }
unset OPS_ADMIN_HEX MONITOR_HEX APP_RW_HEX APP_RO_HEX APP_MIGRATOR_HEX APP_BACKUP_HEX
exec bash /bootstrap/migrate.sh
