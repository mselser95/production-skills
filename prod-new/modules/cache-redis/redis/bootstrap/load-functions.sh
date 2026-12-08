#!/bin/sh
# load-functions.sh - keep the shipped function library (conf/functions/cacheguards.lua) loaded.
# Runs in the `functions` compose service as the ACL user `loader`, which may only FUNCTION LOAD and
# FUNCTION LIST. The cache keeps no persistence, so a restart empties the function library: this loop
# puts it back within LOAD_INTERVAL seconds. While it is missing, a guarded fill fails with an error
# and the client fills nothing (the safe side: a miss, never a stale write).
#   first pass: FUNCTION LOAD REPLACE (a new release of the library file takes effect)
#   later passes: load only when the library is absent
# Password and TLS material are files under /run/secrets; the password reaches one process only.
set -eu
lib="${LOAD_LIB:-/functions/cacheguards.lua}"
host="${LOAD_HOST:-valkey}"
interval="${LOAD_INTERVAL:-5}"
once="${LOAD_ONCE:-0}"
cli() {
  VALKEYCLI_USER=loader VALKEYCLI_AUTH="$(cat /run/secrets/loader_password)" \
    valkey-cli --tls --cacert /run/secrets/tls_ca -h "$host" "$@"
}
first=1
while :; do
  if out="$(cli FUNCTION LIST LIBRARYNAME cacheguards 2>&1)"; then
    case "$out" in
      *cacheguards*) [ "$first" = 1 ] && load=REPLACE || load="" ;;
      *) load=NEW ;;
    esac
    if [ -n "$load" ]; then
      args="FUNCTION LOAD"; [ "$load" = REPLACE ] && args="FUNCTION LOAD REPLACE"
      # shellcheck disable=SC2086
      if res="$(cli -x $args < "$lib" 2>&1)"; then echo "load-functions: loaded $res"; else echo "load-functions: load failed: $res"; fi
    fi
    first=0
  else
    echo "load-functions: server not ready: $out"
  fi
  [ "$once" = 1 ] && exit 0
  sleep "$interval"
done
