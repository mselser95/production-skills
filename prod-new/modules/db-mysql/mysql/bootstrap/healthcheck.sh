#!/bin/sh
# healthcheck.sh - healthy only when the FINAL server (TCP is off during the image's first-start phase) answers a
# real query over verified TLS. The login is the image's own USAGE-only `healthcheck` account; its random password
# lives in an option file inside the data volume, so no password is on argv or in the environment.
exec mariadb --defaults-extra-file=/var/lib/mysql/.my-healthcheck.cnf --protocol=tcp -h127.0.0.1 \
  --ssl-ca=/run/secrets/mysql_ca --ssl-verify-server-cert -e 'SELECT 1' >/dev/null
