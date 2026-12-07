#!/usr/bin/env bash
# sql.sh [ACCOUNT] [clickhouse-client args...] - operator shortcut, run INSIDE a job that shares the server's network namespace
# (docker compose run --rm --entrypoint bash bootstrap /bootstrap/sql.sh ...): one client over verified TLS. ACCOUNT is one of
# ch_admin (default), app_ro, app_rw, app_migrator, app_ledger, monitor, backup; its password comes from /run/secrets.
#   bash bootstrap/dc.sh run --rm --entrypoint bash bootstrap /bootstrap/sql.sh ch_admin -q 'SELECT version()'
set -euo pipefail
# shellcheck source=/dev/null
. /bootstrap/lib.sh
acct=ch_admin
case ${1:-} in ch_admin|app_ro|app_rw|app_migrator|app_ledger|monitor|backup) acct=$1; shift;; esac
case $acct in
  ch_admin) pwf=/run/secrets/ch_admin_password;;
  app_migrator) pwf=/run/secrets/ch_migrator_password;;
  app_ledger) pwf=/run/secrets/ch_ledger_password;;
  *) pwf=/run/secrets/ch_${acct}_password;;
esac
cnf=$(mktemp); trap 'rm -f "$cnf"' EXIT
mk_cnf "$cnf" "$acct" "$pwf" tcp
clickhouse-client --config-file "$cnf" "$@"
