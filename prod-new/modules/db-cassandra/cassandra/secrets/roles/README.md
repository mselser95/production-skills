Application roles added by a user of the unit: one `cassandra_<name>_password.example` file per role here (name = the `@PW:<name>@` placeholder in bootstrap/10-roles.cql).
`bootstrap/tls-init.sh` generates the real secret next to it (git-ignored); compose mounts this directory read-only into the tools container, so a new role needs no compose edit and no repin.
