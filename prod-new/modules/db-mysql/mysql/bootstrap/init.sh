#!/usr/bin/env bash
# init.sh - one-shot bootstrap job: (1) the ledger schema and the accounts, as root over the unix socket, (2) the migrations.
# Passwords are escaped by sql_esc into user variables (SET @pw_x = '...'); 10-roles.sql only ever sees the
# variables, through QUOTE() inside a prepared ALTER USER. No SQL is built by substituting a secret into a template.
set -euo pipefail
# shellcheck source=/dev/null
. /bootstrap/lib.sh
S=/run/secrets
RC=$(mktemp); trap 'rm -f "$RC"' EXIT
mk_cnf "$RC" root "$S/mysql_root_password" socket
# the ledger first: the ledger account's table-level grant needs the table to exist
mariadb --defaults-extra-file="$RC" --protocol=socket < /bootstrap/ledger.sql
{
  printf 'SET SESSION sql_log_bin = 0;\n'
  for r in migrator ledger app_rw app_ro monitor backup; do
    printf "SET @pw_%s = '%s';\n" "$r" "$(sql_esc "$(read_secret "$S/mysql_${r}_password")")"
  done
  cat /bootstrap/10-roles.sql
} | mariadb --defaults-extra-file="$RC" --protocol=socket
bash /bootstrap/migrate.sh
