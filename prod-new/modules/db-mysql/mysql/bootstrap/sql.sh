#!/usr/bin/env bash
# sql.sh [TOOL] [args...] - operator shortcut inside the server container: run mariadb (default) or mariadb-dump as
# root over the unix socket, the password taken from the secret file through a temporary option file.
#   docker compose exec mysql bash /bootstrap/sql.sh -e 'SHOW GLOBAL STATUS LIKE "Uptime"'
#   docker compose exec mysql bash /bootstrap/sql.sh mariadb-dump --single-transaction app > app.sql
set -euo pipefail
# shellcheck source=/dev/null
. /bootstrap/lib.sh
tool=mariadb
case ${1:-} in mariadb|mariadb-dump|mariadb-admin) tool=$1; shift;; esac
cnf=$(mktemp); trap 'rm -f "$cnf"' EXIT
mk_cnf "$cnf" root /run/secrets/mysql_root_password socket
"$tool" --defaults-extra-file="$cnf" --protocol=socket "$@"
