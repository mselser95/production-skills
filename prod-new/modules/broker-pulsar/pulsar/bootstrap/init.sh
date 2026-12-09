#!/usr/bin/env bash
# init.sh - render the secrets of the dev stack, once. Nothing secret is stored in the repository: the signing key and
# the tokens are generated here with the pinned image's own `pulsar tokens` tool.
# Doc: https://pulsar.apache.org/docs/4.2.x/security-jwt/ (tokens create-secret-key / tokens create --secret-key --subject --expiry-time)
# Usage: bash bootstrap/init.sh [secrets-dir]    (default: ../secrets next to this script)
# Tokens: bootstrap-admin (superuser, the admin step), broker-internal (superuser, the broker's own clients),
# one token per APP role named in namespaces/namespaces.json (no superuser): secrets/pulsar_app_<role>_token.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
dest=${1:-$here/secrets}
lock() { awk -F' *= *' -v k="$1" '$1==k".image"{i=$2} $1==k".tag"{t=$2} $1==k".digest"{d=$2} END{print i":"t"@"d}' "$here/image.lock"; }
img=$(lock pulsar)
mkdir -p "$dest"; chmod 700 "$dest"; umask 077
uidgid="$(id -u):0"
tool() { docker run --rm --init --network none --cpus 1 --memory 512m --pids-limit 400 -e PULSAR_MEM=-Xmx128m --user "$uidgid" -v "$dest":/s --entrypoint sh "$img" -c "$1"; }
[ -s "$dest/pulsar_token_secret_key" ] || tool 'bin/pulsar tokens create-secret-key --output /s/pulsar_token_secret_key' >/dev/null
mk() { # mk <role> <expiry> <file>
  [ -s "$dest/$3" ] || tool "bin/pulsar tokens create --secret-key file:///s/pulsar_token_secret_key --subject '$1' --expiry-time '$2' | tr -d '\\n' > /s/$3"
}
mk bootstrap-admin 30d pulsar_admin_token
mk broker-internal 30d pulsar_broker_token
for role in $(python3 -I "$here/../scripts/pulsar_plan.py" app-roles "$here/namespaces/namespaces.json"); do
  mk "$role" 90d "pulsar_app_${role}_token"
done
chmod 600 "$dest"/pulsar_* 2>/dev/null || true
echo "init: secrets in $dest"
