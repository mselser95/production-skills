#!/usr/bin/env bash
# Healthy only when a real query succeeds over verified TLS: as ops_admin, or as sa on the very first start (before the bootstrap disables it).
bash /bootstrap/sql.sh ops_admin -h -1 -Q "SET NOCOUNT ON; SELECT 1" >/dev/null 2>&1 || SQLSH_ALLOW_SA=1 bash /bootstrap/sql.sh sa -h -1 -Q "SET NOCOUNT ON; SELECT 1" >/dev/null 2>&1
