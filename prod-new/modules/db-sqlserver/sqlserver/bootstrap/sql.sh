#!/usr/bin/env bash
# sql.sh ACCOUNT [sqlcmd args...] - one verified-TLS sqlcmd session. The password comes from a secret file through SQLCMDPASSWORD (never argv);
# the CA is the only trust root (SSL_CERT_FILE); `-C` (trust the server certificate) is never used. Contained users log in to database app.
set -euo pipefail
a=${1:?usage: sql.sh ACCOUNT [sqlcmd args]}; shift
db=
case $a in
  sa) u=sa; f=mssql_sa_password;;
  ops_admin) u=ops_admin; f=mssql_ops_admin_password;;
  monitor) u=monitor; f=mssql_monitor_password;;
  app_rw|app_ro|app_migrator|app_backup) u=$a; f=mssql_${a}_password; db=app;;
  *) echo "sql.sh: unknown account $a" >&2; exit 2;;
esac
SQLCMDPASSWORD=$(cat "/run/secrets/$f"); export SQLCMDPASSWORD
SSL_CERT_FILE=/run/secrets/mssql_ca; export SSL_CERT_FILE
exec /opt/mssql-tools18/bin/sqlcmd -S localhost,1433 -N -U "$u" ${db:+-d "$db"} -b -W -l 15 "$@"
