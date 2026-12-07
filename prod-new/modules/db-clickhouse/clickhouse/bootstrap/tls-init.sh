#!/usr/bin/env bash
# tls-init.sh DIR - DEV ONLY: write a throwaway CA, a server certificate, one random password per account and the admin password
# HASH substitution file into DIR. Needs openssl. Never used for prod, never committed (DIR is git-ignored).
# Modes: DIR 0700, every file 0400, owned by whoever runs this. Docker Desktop lets the container read them; on a Linux host
# chown each file to uid 101 (the server's user) - see README, "Secrets".
set -euo pipefail
d=${1:?usage: tls-init.sh DIR}
umask 077
mkdir -p "$d"
cd "$d"
openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ch_ca -days 30 -subj "/CN=dev-ca" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout ch_server_key -out server.csr -subj "/CN=clickhouse" 2>/dev/null
printf 'subjectAltName=DNS:clickhouse,DNS:localhost,IP:127.0.0.1\n' > san.ext
openssl x509 -req -in server.csr -CA ch_ca -CAkey ca.key -CAcreateserial -out ch_server_cert -days 30 -extfile san.ext 2>/dev/null
for r in admin app_rw app_ro migrator ledger monitor backup; do openssl rand -hex 24 | tr -d '\n' > "ch_${r}_password"; done
# the substitution file the server reads (include_from): the admin's SHA-256 hash, not the password
h=$(openssl dgst -sha256 -r < ch_admin_password | cut -d' ' -f1)
printf '<clickhouse><ch_admin_hash>%s</ch_admin_hash></clickhouse>\n' "$h" > ch_admin_hash
rm -f ca.key server.csr san.ext ch_ca.srl ca.srl
chmod 0700 .
chmod 0400 ./*
