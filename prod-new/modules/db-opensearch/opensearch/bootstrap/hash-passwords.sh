#!/bin/sh
# hash-passwords.sh [users|keystore] - runs in the one-shot `hasher` service.
#   users     (default) reads /run/secrets/os_<user>_password, writes internal_users.yml to stdout with BCrypt hashes.
#   keystore  prints (base64) a fresh EMPTY opensearch.keystore: the node's root filesystem is read-only and the node insists on
#             a keystore file, so it is mounted in as a secret instead of being created at start.
#           The password reaches hash.sh through an environment variable of that ONE command (-env), never argv.
set -eu
if [ "${1:-users}" = keystore ]; then
  cp -r /usr/share/opensearch/config /tmp/conf
  OPENSEARCH_PATH_CONF=/tmp/conf /usr/share/opensearch/bin/opensearch-keystore create >/dev/null 2>&1
  base64 </tmp/conf/opensearch.keystore
  exit 0
fi
printf '_meta: {type: internal_users, config_version: 2}\n'
for u in migrator app_rw app_ro monitor snapshot; do
  h=$(OS_PW=$(cat "/run/secrets/os_${u}_password") /usr/share/opensearch/plugins/opensearch-security/tools/hash.sh -env OS_PW | tail -n 1)
  # shellcheck disable=SC2016  # a literal BCrypt prefix
  case $h in '$2'*) ;; *) echo "hash-passwords: no bcrypt hash for $u" >&2; exit 1;; esac
  printf '%s:\n  hash: "%s"\n  reserved: false\n  description: "generated at bring-up"\n' "$u" "$h"
done
