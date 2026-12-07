# secrets/

Only `*.example` placeholders live here. `bootstrap/tls-init.sh <dir>` writes the real dev material
(into this directory or any directory named by `MYSQL_SECRETS_DIR`): `mysql_ca`, `mysql_server_cert`,
`mysql_server_key`, `mysql_{root,app_rw,app_ro,migrator,monitor,backup}_password` and `exporter_cnf`.
Nothing but the examples is committed. Production: take the files from your secret manager, issue
certificates from your own CA, and put the data volume on encrypted storage.
