#!/usr/bin/env bash
# init.sh - one-shot bootstrap job: (1) the ledger schema, (2) the accounts, roles, profiles, quotas, as ch_admin over verified TLS
# on loopback (this job shares the server's network namespace), (3) the migrations. Only SHA-256 hashes of the account passwords
# reach the server, on stdin as SET param_... lines that 10-roles.sql consumes through {name:String} parameters.
# POLICY GATE FIRST: with no valid verdict from the policy service (lib.sh policy_verdict_check, the same function migrate.sh calls) NOTHING is sent to the database, not even the
# module's own ledger and roles scripts. The paths below are plain assignments (not environment) so the selftest can point a copy of this file at scratch directories.
set -euo pipefail
boot=/bootstrap; verdict=/verdict/verdict; S=/run/secrets
# shellcheck source=/dev/null
. "$boot/lib.sh"
policy_verdict_check "${MIGRATIONS_DIR:-/migrations}" "$verdict" "$boot"
AC=$(mktemp); trap 'rm -f "$AC"' EXIT
mk_cnf "$AC" ch_admin "$S/ch_admin_password" tcp
clickhouse-client --config-file "$AC" --multiquery < "$boot/ledger.sql"
{
  for r in migrator ledger app_rw app_ro monitor backup; do
    printf "SET param_pw_%s = '%s';\n" "$r" "$(sql_hash "$S/ch_${r}_password")"
  done
  cat "$boot/10-roles.sql"
} | clickhouse-client --config-file "$AC" --multiquery
bash "$boot/migrate.sh"
