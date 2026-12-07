#!/usr/bin/env bash
# tls-init.sh [SECRETS_DIR] - generate the throwaway CA, the server keystore, the random role and JMX passwords and the exporter
# config. Runs keytool inside the pinned image (no tool on the host). Files 0400, directory 0700, git-ignored. Re-running
# replaces everything (new CA, new passwords): stop the stack first.
set -euo pipefail
MOD=$(cd "$(dirname "$0")/.." && pwd)
D=${1:-$MOD/secrets}
mkdir -p "$D"; chmod 0700 "$D"
IMG=$(awk -F' = ' '$1=="cassandra.image"{i=$2} $1=="cassandra.tag"{t=$2} $1=="cassandra.digest"{d=$2} END{print i ":" t "@" d}' "$MOD/image.lock")
W=$(mktemp -d "${TMPDIR:-/tmp}/cassandra-tls.XXXXXX"); trap 'rm -rf "$W"' EXIT
(umask 077
  openssl rand -hex 24 > "$W/ksp"
  for e in "$MOD"/secrets/roles/cassandra_*_password.example; do   # application roles added by a user of the unit: one example file each, no compose edit
    [ -e "$e" ] || continue
    mkdir -p "$W/roles"; openssl rand -hex 24 > "$W/roles/$(basename "$e" .example)"
  done
  for n in admin app_rw app_ro migrator monitor backup jmx_monitor jmx_backup jmx_admin; do openssl rand -hex 24 > "$W/cassandra_${n}_password"; done)
docker run --rm --user "$(id -u):$(id -g)" --entrypoint bash -v "$W:/w" -w /w "$IMG" -ec '
  umask 077
  SAN="san=dns:cassandra,dns:localhost,ip:127.0.0.1"
  keytool -genkeypair -alias ca -keyalg EC -groupname secp256r1 -validity 30 -dname "CN=throwaway CA" -ext bc:c=ca:true -ext ku=keyCertSign,cRLSign -keystore ca.p12 -storetype PKCS12 -storepass:file ksp -keypass:file ksp
  keytool -genkeypair -alias server -keyalg EC -groupname secp256r1 -validity 30 -dname "CN=cassandra" -ext "$SAN" -keystore ks.p12 -storetype PKCS12 -storepass:file ksp -keypass:file ksp
  keytool -certreq -alias server -keystore ks.p12 -storepass:file ksp -ext "$SAN" | keytool -gencert -alias ca -keystore ca.p12 -storepass:file ksp -validity 30 -ext "$SAN" -ext eku=serverAuth -rfc > server.pem
  keytool -exportcert -alias ca -keystore ca.p12 -storepass:file ksp -rfc > ca.pem
  keytool -importcert -noprompt -alias ca -file ca.pem -keystore ks.p12 -storepass:file ksp
  keytool -importcert -noprompt -alias server -file server.pem -keystore ks.p12 -storepass:file ksp
' >/dev/null 2>"$W/keytool.err" || { cat "$W/keytool.err" >&2; exit 1; }
{ cat "$MOD/conf/jmx_exporter.yml"; printf 'username: monitor\npassword: %s\n' "$(cat "$W/cassandra_jmx_monitor_password")"; } > "$W/cassandra_exporter_config"
cp "$W/ca.pem" "$W/cassandra_ca"; cp "$W/ks.p12" "$W/cassandra_keystore"; cp "$W/ksp" "$W/cassandra_keystore_password"
cd "$W"
for f in cassandra_ca cassandra_keystore cassandra_keystore_password cassandra_exporter_config cassandra_*_password; do
  install -m 0400 "$W/$f" "$D/$f.new"; mv -f "$D/$f.new" "$D/$f"
done
mkdir -p "$D/roles"; chmod 0700 "$D/roles"
for f in "$W"/roles/*; do [ -e "$f" ] || continue; cp "$f" "$D/roles/.new"; chmod 0400 "$D/roles/.new"; mv -f "$D/roles/.new" "$D/roles/$(basename "$f")"; done
echo "tls-init: wrote $(find "$D" -maxdepth 1 -type f ! -name '*.example' ! -name .gitignore ! -name README.md | wc -l | tr -d ' ') files to $D"
