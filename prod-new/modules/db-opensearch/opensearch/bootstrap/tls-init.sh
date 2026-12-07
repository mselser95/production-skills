#!/usr/bin/env bash
# tls-init.sh [SECRETS_DIR] - generates the THROWAWAY dev material at bring-up: a private CA, the node certificate, the
# security-admin client certificate, the monitoring client certificate (the exporter logs in with it, no password in env or
# argv) and one random password per internal user. Everything lands in the git-ignored secrets dir with mode 0400 (dir 0700).
# Nothing is ever committed. Existing files are kept (idempotent); delete the dir to rotate. Production: replace the CA with
# yours and keep the same file names (README, "Going to production").
set -euo pipefail
umask 077
D=${1:-"$(cd "$(dirname "$0")/.." && pwd)/secrets"}
mkdir -p "$D"; chmod 0700 "$D"
command -v openssl >/dev/null || { echo "tls-init: openssl is required" >&2; exit 1; }
W=$(mktemp -d "${TMPDIR:-/tmp}/os-tls.XXXXXX"); trap 'rm -rf "$W"' EXIT
put() { [ -e "$D/$1" ] && return 0; cat >"$D/$1"; chmod 0400 "$D/$1"; }
if [ ! -e "$D/os_ca" ]; then
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:3072 -out "$W/ca.key" 2>/dev/null
  openssl req -x509 -new -key "$W/ca.key" -sha256 -days 30 -subj "/O=db-opensearch/CN=throwaway-ca" \
    -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign -addext subjectKeyIdentifier=hash -out "$W/ca.pem"
  put os_ca <"$W/ca.pem"; put os_ca_key <"$W/ca.key"
fi
# leaf NAME SUBJECT SAN-or-empty
leaf() {
  [ -e "$D/os_$1_cert" ] && return 0
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$W/$1.key" 2>/dev/null   # PKCS#8, what the plugin reads
  openssl req -new -key "$W/$1.key" -subj "$2" -out "$W/$1.csr"
  { printf 'basicConstraints=CA:FALSE\nsubjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid\n'
    if [ -n "$3" ]; then printf 'extendedKeyUsage=serverAuth,clientAuth\nsubjectAltName=%s\n' "$3"; else printf 'extendedKeyUsage=clientAuth\n'; fi
  } >"$W/$1.ext"
  openssl x509 -req -in "$W/$1.csr" -CA "$D/os_ca" -CAkey "$D/os_ca_key" -CAcreateserial -CAserial "$W/ca.srl" -days 30 -sha256 -extfile "$W/$1.ext" -out "$W/$1.pem" 2>/dev/null
  put "os_$1_cert" <"$W/$1.pem"; put "os_$1_key" <"$W/$1.key"
}
leaf node  "/O=db-opensearch/CN=opensearch" "DNS:opensearch,DNS:localhost,IP:127.0.0.1"
leaf secadmin "/O=db-opensearch/CN=sec-admin" ""
leaf monitor  "/O=db-opensearch/CN=monitor" ""
for u in migrator app_rw app_ro monitor snapshot; do
  [ -e "$D/os_${u}_password" ] || { openssl rand -base64 30 | tr -d '\n=' | put "os_${u}_password"; }
done
echo "tls-init: material in $D (mode 0400, git-ignored)"
