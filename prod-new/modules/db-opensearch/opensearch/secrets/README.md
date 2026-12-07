# secrets/

Nothing in this directory is committed except the `*.example` placeholders. `bash bootstrap/security-init.sh` generates, at
bring-up, mode 0400 (directory 0700):

- `os_ca`, `os_ca_key`: a THROWAWAY CA (30 days). `os_node_cert/_key`: the node, `os_secadmin_cert/_key`: the security-admin client
  certificate (loads the security configuration), `os_monitor_cert/_key`: the exporter and health check client certificate.
- `os_<user>_password` for migrator, app_rw, app_ro, monitor, snapshot: random, one file per user, never the default `admin:admin`.
- `os_internal_users`: the BCrypt-hashed internal users file derived from those passwords, `os_keystore`: an empty keystore.

Production: bring your own CA and keep the same file names; keep the CA key out of the host that runs the nodes.
