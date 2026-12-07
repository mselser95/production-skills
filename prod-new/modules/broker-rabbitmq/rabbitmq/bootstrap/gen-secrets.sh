#!/usr/bin/env bash
# Render everything secret into secrets/ (gitignored): a throwaway dev CA and server certificate
# (30 days, SAN localhost / rabbitmq / 127.0.0.1), one password file per user, and the
# definitions.json with real password hashes. Usage: bash bootstrap/gen-secrets.sh [outdir]
# (default: ./secrets). Needs openssl and python3. Passwords come from the OS CSPRNG and are
# never printed. Refuses to overwrite. Production uses certificates from your own PKI, not this CA.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
gen="$here/../scripts/rabbitmq_defs.py"
out=${1:-$here/secrets}
[ -e "$out/definitions.json" ] && { echo "gen-secrets: $out/definitions.json exists; remove it to rotate" >&2; exit 1; }
umask 077
mkdir -p "$out"
chmod 700 "$out"
work=$(mktemp -d "${TMPDIR:-/tmp}/pskl-rabbitmq-gen.XXXXXX")
trap 'rm -rf "$work"' EXIT
openssl ecparam -name prime256v1 -genkey -noout -out "$work/ca.key"
openssl req -x509 -new -key "$work/ca.key" -sha256 -days 30 -subj "/CN=rabbitmq-dev-ca" -addext "basicConstraints=critical,CA:TRUE" -addext "subjectKeyIdentifier=hash" -addext "keyUsage=critical,keyCertSign,cRLSign" -out "$work/ca.pem"
openssl ecparam -name prime256v1 -genkey -noout -out "$work/server.key"
openssl req -new -key "$work/server.key" -subj "/CN=localhost" -out "$work/server.csr"
printf 'subjectAltName=DNS:localhost,DNS:rabbitmq,IP:127.0.0.1\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\nkeyUsage=digitalSignature\nauthorityKeyIdentifier=keyid\nsubjectKeyIdentifier=hash\n' > "$work/ext.cnf"
openssl x509 -req -in "$work/server.csr" -CA "$work/ca.pem" -CAkey "$work/ca.key" -CAcreateserial -days 30 -sha256 -extfile "$work/ext.cnf" -out "$work/server.pem"
cp "$work/ca.pem" "$work/server.pem" "$work/server.key" "$out/"
python3 -I "$gen" render "$here/.." "$out"
chmod 600 "$out"/*
echo "gen-secrets: wrote ca.pem server.pem server.key definitions.json and the password files in $out"
