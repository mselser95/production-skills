# secrets/

Only `*.example` placeholders live here. `bootstrap/tls-init.sh <dir>` writes the real dev material (into this directory or any
directory named by `CLICKHOUSE_SECRETS_DIR`): `ch_ca`, `ch_server_cert`, `ch_server_key`, `ch_{admin,app_rw,app_ro,migrator,ledger,monitor,backup}_password`
and `ch_admin_hash` (an XML substitution file holding the SHA-256 HASH of the admin password, which the server reads with `include_from`).
Nothing but the examples is committed. All files are mode 0400; on Linux chown each to the uid that reads it (101 for the server and the
jobs, 65534 for Prometheus). Production: take the files from your secret manager, issue certificates from your own CA, and put the data
volume on encrypted storage.
