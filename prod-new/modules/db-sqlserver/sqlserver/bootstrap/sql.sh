#!/usr/bin/env bash
# sql.sh ACCOUNT [sqlcmd args...] - one verified-TLS sqlcmd session. The password comes from a secret file through SQLCMDPASSWORD (never argv);
# the CA is the only trust root (SSL_CERT_FILE); `-C` (trust the server certificate) is never used. Contained users log in to database app.
set -euo pipefail
# Opt-outs are FLAGS, honoured only when the parent process is the named bootstrap script (its command line is read from /proc and compared field by field in caller.sh), never an inheritable
# environment variable: --subst (init.sh only: the bootstrap SQL receives hex-encoded passwords as variables), --allow-sa (init.sh, healthcheck.sh, sa-probe.sh).
subst=0; allow_sa=0
# shellcheck source=/dev/null
. "$(dirname "${BASH_SOURCE[0]}")/caller.sh"
cl=(); mapfile -d '' -t cl </proc/$PPID/cmdline 2>/dev/null || cl=()
while [ "${1:-}" = --subst ] || [ "${1:-}" = --allow-sa ]; do
  caller_ok "$1" ${cl[@]+"${cl[@]}"} || { echo "sql.sh: $1 is refused for this caller" >&2; exit 2; }
  case $1 in --subst) subst=1;; --allow-sa) allow_sa=1;; esac
  shift
done
a=${1:?usage: sql.sh [--subst] [--allow-sa] ACCOUNT [client args]}; shift
db=
case $a in
  sa) [ "$allow_sa" = 1 ] || { echo "sql.sh: the sa principal is refused (it is disabled after the bootstrap; only the first-start bootstrap, the healthcheck and the sa probe opt in)" >&2; exit 2; }
      u=sa; f=mssql_sa_password;;
  ops_admin) u=ops_admin; f=mssql_ops_admin_password;;
  monitor) u=monitor; f=mssql_monitor_password;;
  app_rw|app_ro|app_migrator|app_backup) u=$a; f=mssql_${a}_password; db=app;;
  *) echo "sql.sh: unknown account $a" >&2; exit 2;;
esac
# -x: no $(var) substitution and no environment-variable expansion inside the script text, so a file cannot read SQLCMDPASSWORD back through a view or a string.
# Only the bootstrap SQL (hex-encoded passwords arrive as $(NAME)) opts out, with --subst from init.sh; migrate.sh never does. -X is not used: it also disables
# SQLCMDPASSWORD, the only way to hand sqlcmd a password without argv (this image ships the ODBC sqlcmd 18.6, not go-sqlcmd). The sqlcmd page documents no file or stdin
# input (https://learn.microsoft.com/sql/tools/sqlcmd/sqlcmd-utility); the `:CONNECT -P` script route is unproven here: see README, "Credentials in the process environment".
SUBST=(-x); [ "$subst" = 1 ] && SUBST=()
SQLCMDPASSWORD=$(cat "/run/secrets/$f"); export SQLCMDPASSWORD
SSL_CERT_FILE=/run/secrets/mssql_ca; export SSL_CERT_FILE
exec /opt/mssql-tools18/bin/sqlcmd -S localhost,1433 -N -U "$u" ${db:+-d "$db"} -b -W -l 15 ${SUBST[@]+"${SUBST[@]}"} "$@"
