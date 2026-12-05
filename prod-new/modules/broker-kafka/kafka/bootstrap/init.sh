#!/bin/sh
# init.sh - create the DEV secrets and the DEV CA + keystores into ./secrets and ./tls (both gitignored),
# and fetch the jmx agent jar (sha256-pinned). Run with the broker image's own openssl/keytool:
#   docker run --rm --user 1000:1000 -v "$PWD":/k -w /k --entrypoint sh <kafka image> /k/bootstrap/init.sh
# Idempotent: existing files are kept. DEV only: a real deployment issues certificates from its own CA.
set -eu
umask 077   # secrets, the CA key and the keystores are 0600 and their directories 0700: readable only by the uid that runs this
mkdir -p secrets tls observability/jmx
chmod 700 secrets tls observability/jmx
gen() { [ -s "secrets/$1" ] || { head -c 36 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 32 > "secrets/$1"; }; }
gen kafka_admin_password; gen kafka_tls_password; gen kafka_exporter_password
pw="$(cat secrets/kafka_tls_password)"
if [ ! -s tls/keystore.p12 ]; then
  openssl req -x509 -newkey rsa:3072 -sha256 -nodes -days 30 -subj "/CN=dev-ca" -keyout tls/ca.key -out tls/ca.crt 2>/dev/null
  openssl req -newkey rsa:3072 -sha256 -nodes -subj "/CN=kafka" -keyout tls/server.key -out tls/server.csr 2>/dev/null
  printf 'subjectAltName=DNS:kafka,DNS:localhost,IP:127.0.0.1\nextendedKeyUsage=serverAuth,clientAuth\n' > tls/ext.cnf
  openssl x509 -req -sha256 -days 30 -in tls/server.csr -CA tls/ca.crt -CAkey tls/ca.key -CAcreateserial -extfile tls/ext.cnf -out tls/server.crt 2>/dev/null
  openssl pkcs12 -export -in tls/server.crt -inkey tls/server.key -certfile tls/ca.crt -name kafka -passout "pass:$pw" -out tls/keystore.p12
  keytool -importcert -noprompt -alias dev-ca -file tls/ca.crt -keystore tls/truststore.p12 -storetype PKCS12 -storepass "$pw" >/dev/null
  rm -f tls/server.csr tls/ext.cnf tls/ca.srl
fi
chmod 600 secrets/kafka_admin_password secrets/kafka_tls_password secrets/kafka_exporter_password tls/*.key tls/*.p12
chmod 644 tls/ca.crt   # public certificate: the exporter container (another uid) mounts it
sh bootstrap/fetch-jmx-agent.sh
