#!/usr/bin/env bash
# tls-init.sh DIR - DEV ONLY: write a throwaway CA (30 days), a server certificate, and one random password per account into DIR.
# Needs openssl. Never used for production, never committed (DIR is git-ignored). DIR is 0700, every file 0400. Docker Desktop lets the
# container read them; on a Linux host chown each file to uid 10001 (the server's user) - see README, "Secrets".
set -euo pipefail
d=${1:?usage: tls-init.sh DIR}
umask 077
mkdir -p "$d"
cd "$d"
openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out mssql_ca -days 30 -subj "/CN=dev-ca" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout mssql_server_key -out server.csr -subj "/CN=localhost" 2>/dev/null
printf 'subjectAltName=DNS:localhost,DNS:sqlserver,IP:127.0.0.1\nextendedKeyUsage=serverAuth\n' > san.ext
openssl x509 -req -in server.csr -CA mssql_ca -CAkey ca.key -CAcreateserial -out mssql_server_cert -days 30 -extfile san.ext 2>/dev/null
# 'Aa1!' + random hex: satisfies the server's password policy (three of four character classes)
for r in sa ops_admin app_rw app_ro app_migrator app_backup monitor; do printf 'Aa1!%s' "$(openssl rand -hex 24)" > "mssql_${r}_password"; done
# the exporter's whole configuration is ONE file (DSN with the monitor password, verified TLS against the dev CA); '!' is URL-encoded
mp=$(cat mssql_monitor_password)
printf '%s\n' 'global:' '  scrape_timeout: 10s' '  scrape_timeout_offset: 500ms' '  min_interval: 0s' '  max_connections: 2' '  max_idle_connections: 1' 'target:' \
  "  data_source_name: 'sqlserver://monitor:${mp//!/%21}@localhost:1433?encrypt=true&TrustServerCertificate=false&certificate=/run/secrets/mssql_ca'" \
  '  collectors: [mssql]' 'collector_files:' '  - /etc/sql_exporter/mssql.collector.yml' > mssql_exporter_config
unset mp
rm -f ca.key server.csr san.ext mssql_ca.srl ca.srl
chmod 0700 .
chmod 0400 ./*
