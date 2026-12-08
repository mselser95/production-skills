#!/usr/bin/env bash
# gen-streams-acl.sh - render ../secrets/streams.acl from conf/streams.acl.example and
# ../secrets/streams_<user>_password. Only the SHA-256 of a password enters the ACL file. A
# missing password file is generated at random (printed nowhere; read it from secrets/).
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
sec="${1:-$root/../secrets}"
umask 077
mode="${SECRET_MODE:-0600}"
sha() { if command -v sha256sum >/dev/null; then sha256sum | cut -d' ' -f1; else shasum -a 256 | cut -d' ' -f1; fi; }
out="$(grep "^user " "$root/conf/streams.acl.example")"
for u in producer consumer deadletter janitor monitor admin; do
  f="$sec/streams_${u}_password"
  [ -s "$f" ] || head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$f"
  h="$(tr -d '\n' < "$f" | sha)"
  up="$(echo "$u" | tr a-z A-Z)"
  out="${out//__${up}_SHA256__/$h}"
done
printf '%s\n' "$out" > "$sec/streams.acl"
chmod "$mode" "$sec"/streams.acl "$sec"/streams_*_password
