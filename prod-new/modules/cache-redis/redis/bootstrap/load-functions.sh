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
# cli <command words...> | cli -x <command words...> < payload: the password rides on the client's STDIN as a first
# AUTH line, never on argv and never in an environment (valkey-cli has no credential file). A payload is sent as one
# double-quoted token of \xHH escapes, so a Lua library of any content is one safe argument. The AUTH reply is dropped.
cli() {
  cli_x=0; [ "${1:-}" = "-x" ] && { cli_x=1; shift; }
  cli_line="$*"
  if [ "$cli_x" = 1 ]; then
    cli_line="$cli_line \"$(od -An -v -tx1 | tr -d ' \n' | sed 's/\(..\)/\\x\1/g')\""
  fi
  cli_out="$({ printf 'AUTH loader %s\n' "$(cat /run/secrets/loader_password)"; printf '%s\n' "$cli_line"; } |
    valkey-cli --tls --cacert /run/secrets/tls_ca -h "$host" 2>&1)" || { printf '%s\n' "$cli_out"; return 1; }
  printf '%s\n' "$cli_out" | sed '1{/^OK$/d;}'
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
