#!/bin/sh
# tls-init.sh <dir> - generate a THROWAWAY CA, server and client certificate for LOCAL TESTS ONLY.
# Nothing it writes is committed (secrets/ and the target dir are git-ignored). A real deployment mounts
# certificates from its own CA at the same five file names and never runs this script.
set -eu
dir="${1:?usage: tls-init.sh <dir>}"
umask 077
mkdir -p "$dir"
chmod 0700 "$dir"
cd "$dir"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 2 \
  -subj "/CN=mc-dev-ca" -keyout ca.key -out ca.crt 2>/dev/null
for who in server client; do
  openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -subj "/CN=mc-dev-$who" -keyout "$who.key" -out "$who.csr" 2>/dev/null
  printf 'subjectAltName=DNS:memcached,DNS:localhost,IP:127.0.0.1\n' >"$who.ext"
  openssl x509 -req -in "$who.csr" -CA ca.crt -CAkey ca.key -CAcreateserial -days 2 \
    -extfile "$who.ext" -out "$who.crt" 2>/dev/null
  rm -f "$who.csr" "$who.ext"
done
rm -f ca.key ca.srl
# Private keys 0600 in a 0700 directory, owned by the uid that ran this script. Certificates are public: 0644.
# The memcached container (and the exporter) must run as THAT uid (MEMCACHED_UID / MEMCACHED_GID, see the README).
chmod 0600 ./*.key
chmod 0644 ./*.crt
echo "tls-init: wrote ca/server/client certificates (2 days) to $dir"
