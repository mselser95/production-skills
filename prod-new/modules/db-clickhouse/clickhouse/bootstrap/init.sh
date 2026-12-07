#!/usr/bin/env bash
# init.sh - one-shot bootstrap job: (1) the ledger schema, (2) the accounts, roles, profiles, quotas, as ch_admin over verified TLS
# on loopback (this job shares the server's network namespace), (3) the migrations. Only SHA-256 hashes of the account passwords
# reach the server, on stdin as SET param_... lines that 10-roles.sql consumes through {name:String} parameters.
set -euo pipefail
# shellcheck source=/dev/null
. /bootstrap/lib.sh
S=/run/secrets
AC=$(mktemp); trap 'rm -f "$AC"' EXIT
mk_cnf "$AC" ch_admin "$S/ch_admin_password" tcp
clickhouse-client --config-file "$AC" --multiquery < /bootstrap/ledger.sql
{
  for r in migrator ledger app_rw app_ro monitor backup; do
    printf "SET param_pw_%s = '%s';\n" "$r" "$(sql_hash "$S/ch_${r}_password")"
  done
  cat /bootstrap/10-roles.sql
} | clickhouse-client --config-file "$AC" --multiquery
bash /bootstrap/migrate.sh
