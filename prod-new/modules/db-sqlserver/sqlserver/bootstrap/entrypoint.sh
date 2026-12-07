#!/usr/bin/env bash
# The image's entrypoint wants the sa password in the environment; compose must not carry it, so it is read from a secret file here.
set -euo pipefail
MSSQL_SA_PASSWORD=$(cat /run/secrets/mssql_sa_password)
export MSSQL_SA_PASSWORD
exec /opt/mssql/bin/sqlservr
