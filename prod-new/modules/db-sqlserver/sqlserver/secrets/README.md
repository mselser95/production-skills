Runtime secrets live here as files and are never committed. `bash bootstrap/tls-init.sh DIR` writes a throwaway CA, a server
certificate and one random password per account into DIR (point SQLSERVER_SECRETS_DIR at it). The `*.example` files only show the
file names; each holds the placeholder `change-me`, which the check refuses as a real value.
