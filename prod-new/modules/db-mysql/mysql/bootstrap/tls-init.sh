#!/usr/bin/env bash
# tls-init.sh DIR - DEV ONLY: write a throwaway CA, a server certificate and one random password per account
# into DIR, plus exporter_cnf (the exporter's client option file). Needs openssl. Never used for prod.
# Modes: DIR 0700, every file 0400, owned by whoever runs this. Docker Desktop lets the container read them; on a
# Linux host chown each file to the uid that reads it (see README, "Secrets").
set -euo pipefail
d=${1:?usage: tls-init.sh DIR}
lib=$(cd "$(dirname "$0")" && pwd)/lib.sh
umask 077
mkdir -p "$d"
cd "$d"
openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out mysql_ca -days 30 -subj "/CN=dev-ca" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout mysql_server_key -out server.csr -subj "/CN=mysql" 2>/dev/null
printf 'subjectAltName=DNS:mysql,DNS:localhost,IP:127.0.0.1\n' > san.ext
openssl x509 -req -in server.csr -CA mysql_ca -CAkey ca.key -CAcreateserial -out mysql_server_cert -days 30 -extfile san.ext 2>/dev/null
for r in root app_rw app_ro migrator ledger monitor backup; do openssl rand -hex 24 | tr -d '\n' > "mysql_${r}_password"; done
# shellcheck source=/dev/null
. "$lib"
mk_cnf exporter_cnf monitor mysql_monitor_password exporter
rm -f ca.key server.csr san.ext mysql_ca.srl ca.srl
chmod 0700 .
chmod 0400 ./*
