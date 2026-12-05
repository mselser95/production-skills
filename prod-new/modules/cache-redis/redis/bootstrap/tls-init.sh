#!/usr/bin/env bash
# tls-init.sh - generate TEST certificates into ./secrets (tls_ca, tls_cert, tls_key).
# TEST ONLY: production certificates come from your CA and your secret store. Files are
# 0600 (SECRET_MODE overrides). The container user must be able to read them: on Linux run
# compose as the owning uid (`CACHE_UID=$(id -u) CACHE_GID=$(id -g) docker compose up -d`).
# The CA is a real CA (basicConstraints CA:TRUE critical, keyCertSign+cRLSign) and the leaf
# has serverAuth EKU, so strict X509 clients accept the chain
# (`openssl verify -x509_strict -CAfile tls_ca tls_cert`). The SAN covers the compose
# service name `valkey` (exporter verification) and localhost.
set -euo pipefail
dir="${1:-$(cd "$(dirname "$0")/.." && pwd)/secrets}"
mkdir -p "$dir"
tmp="$(mktemp -d)"
trap 'rm -f "$tmp"/* && rmdir "$tmp"' EXIT
umask 077
mode="${SECRET_MODE:-0600}"
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=cache-test-ca" \
  -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" \
  -addext "subjectKeyIdentifier=hash" \
  -keyout "$tmp/ca.key" -out "$dir/tls_ca" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -subj "/CN=valkey" -keyout "$dir/tls_key" -out "$tmp/srv.csr" 2>/dev/null
printf 'basicConstraints=CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth,clientAuth\nsubjectAltName=DNS:valkey,DNS:localhost,IP:127.0.0.1\nsubjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid\n' > "$tmp/srv.ext"
openssl x509 -req -in "$tmp/srv.csr" -CA "$dir/tls_ca" -CAkey "$tmp/ca.key" -CAcreateserial \
  -CAserial "$tmp/ca.srl" -days 30 -extfile "$tmp/srv.ext" -out "$dir/tls_cert" 2>/dev/null
chmod "$mode" "$dir/tls_ca" "$dir/tls_cert" "$dir/tls_key"
openssl verify -x509_strict -CAfile "$dir/tls_ca" "$dir/tls_cert"
echo "tls-init: wrote tls_ca tls_cert tls_key in $dir (test certificates, 30 days)"
