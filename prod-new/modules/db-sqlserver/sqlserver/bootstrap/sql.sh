#!/usr/bin/env bash
# sql.sh ACCOUNT [sqlcmd args...] - one verified-TLS sqlcmd session. The password comes from a secret file through SQLCMDPASSWORD (never argv);
# the CA is the only trust root (SSL_CERT_FILE); `-C` (trust the server certificate) is never used. Contained users log in to database app.
set -euo pipefail
# Opt-outs are FLAGS, honoured only when the parent process is the named bootstrap script (its command line is read from /proc), never an inheritable
# environment variable: --subst (init.sh only: the bootstrap SQL receives hex-encoded passwords as variables), --allow-sa (init.sh, healthcheck.sh, sa-probe.sh).
subst=0; allow_sa=0
caller=$(tr '\0' ' ' </proc/$PPID/cmdline 2>/dev/null || true)
while [ "${1:-}" = --subst ] || [ "${1:-}" = --allow-sa ]; do
  case $1 in
    --subst) case $caller in */bootstrap/init.sh*) subst=1;; *) echo "sql.sh: --subst is refused for this caller" >&2; exit 2;; esac;;
    --allow-sa) case $caller in */bootstrap/init.sh*|*/bootstrap/healthcheck.sh*|*/bootstrap/sa-probe.sh*) allow_sa=1;; *) echo "sql.sh: --allow-sa is refused for this caller" >&2; exit 2;; esac;;
  esac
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
# SQLCMDPASSWORD, the only way to hand sqlcmd a password without argv (this image ships the ODBC sqlcmd 18.6, not go-sqlcmd).
SUBST=(-x); [ "$subst" = 1 ] && SUBST=()
SQLCMDPASSWORD=$(cat "/run/secrets/$f"); export SQLCMDPASSWORD
SSL_CERT_FILE=/run/secrets/mssql_ca; export SSL_CERT_FILE
exec /opt/mssql-tools18/bin/sqlcmd -S localhost,1433 -N -U "$u" ${db:+-d "$db"} -b -W -l 15 ${SUBST[@]+"${SUBST[@]}"} "$@"
