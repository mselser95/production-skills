#!/usr/bin/env bash
# tls-init.sh DIR - DEV ONLY: write a throwaway CA, server cert, keyFile and one random password
# per role into DIR. Runs inside the pinned image (openssl is there). Never used for prod.
set -euo pipefail
d=${1:?usage: tls-init.sh DIR}
umask 077
mkdir -p "$d"
cd "$d"
openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out mongo_ca -days 30 -subj "/CN=dev-ca" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout server.key -out server.csr -subj "/CN=mongo" 2>/dev/null
printf 'subjectAltName=DNS:mongo,DNS:localhost\n' > san.ext
openssl x509 -req -in server.csr -CA mongo_ca -CAkey ca.key -CAcreateserial -out server.crt -days 30 -extfile san.ext 2>/dev/null
cat server.key server.crt > mongo_server_pem
openssl rand -base64 756 | tr -d '\n' > mongo_keyfile
for r in root app readonly migrator monitor backup; do openssl rand -hex 24 | tr -d '\n' > "mongo_${r}_password"; done
printf 'MONGODB_URI=mongodb://monitor:%s@mongo:27017/admin?tls=true&tlsCAFile=/run/secrets/mongo_ca&directConnection=true&authSource=admin\n' "$(cat mongo_monitor_password)" > exporter.env
rm -f ca.key server.key server.csr server.crt san.ext mongo_ca.srl ca.srl
chmod 0600 ./*   # host side stays private; mongo-live.sh opens them to the container uid for the dev run
