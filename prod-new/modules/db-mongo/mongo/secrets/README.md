# secrets/

Empty on purpose. `bootstrap/tls-init.sh <dir>` writes the dev material here (or into any
directory named by `MONGO_SECRETS_DIR`): `mongo_ca`, `mongo_server_pem`, `mongo_keyfile`,
`mongo_{root,app,readonly,migrator,monitor,backup}_password` and `exporter.env`. Nothing here is committed.
Production: use your secret manager, X.509 for member auth, and volume-level encryption at rest.
