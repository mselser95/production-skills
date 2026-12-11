#!/usr/bin/env bash
# The image's first start wants the sa password in the environment; compose must not carry it, so it is read from a secret file here. Only the FIRST
# start (no master database yet) needs it: on every later start the variable is NOT exported, so after the first restart the server process holds no sa
# password at all (sa is disabled by the bootstrap anyway). On the first start it lives in the server's environment until that restart: the image
# reads it from there and its environment-variable page (https://learn.microsoft.com/sql/linux/sql-server-linux-configure-environment-variables) lists no file or stdin alternative; the mitigations are the file-only secret, the disabled sa and the documented restart.
set -euo pipefail
if [ ! -e /var/opt/mssql/data/master.mdf ]; then
  MSSQL_SA_PASSWORD=$(cat /run/secrets/mssql_sa_password)
  export MSSQL_SA_PASSWORD
else
  unset MSSQL_SA_PASSWORD
fi
exec /opt/mssql/bin/sqlservr
