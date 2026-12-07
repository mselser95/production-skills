#!/usr/bin/env bash
# security-init.sh [SECRETS_DIR] - everything the node needs BEFORE it starts, generated at bring-up and never committed:
# the throwaway CA and certificates + random passwords (tls-init.sh), the BCrypt-hashed internal_users.yml (one-shot `hasher`
# service, passwords never on argv) and an empty keystore (the node root filesystem is read-only). Idempotent; delete the
# secrets dir to rotate. After the node is up, `dc.sh run --rm securityadmin` loads the security configuration.
set -euo pipefail
umask 077
H=$(cd "$(dirname "$0")" && pwd)
D=${1:-"$H/../secrets"}; mkdir -p "$D"; D=$(cd "$D" && pwd)
bash "$H/tls-init.sh" "$D" >/dev/null
export OS_SECRETS_DIR=$D
# shellcheck source=/dev/null
. "$H/lib.sh"
P=${OS_PROJECT:-dbopensearch}
# gen FILE ARG: compose needs every secret file to exist, so an empty placeholder stands in while the hasher runs.
gen() {
  local f=$1 arg=$2
  [ -s "$D/$f" ] && return 0
  rm -f "$D/$f" "$D/$f.new"; : >"$D/$f"; chmod 0400 "$D/$f"
  if [ "$arg" = keystore ]; then dc "$P" run --rm -T hasher keystore 2>/dev/null | openssl base64 -d -A >"$D/$f.new"
  else dc "$P" run --rm -T hasher users 2>/dev/null >"$D/$f.new"; fi
  [ -s "$D/$f.new" ] || { echo "security-init: $arg produced nothing" >&2; rm -f "$D/$f.new"; return 1; }
  rm -f "$D/$f"; mv "$D/$f.new" "$D/$f"; chmod 0400 "$D/$f"
}
gen os_keystore keystore
gen os_internal_users users
echo "security-init: ready in $D"
