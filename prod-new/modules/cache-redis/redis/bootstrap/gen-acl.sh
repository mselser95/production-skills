#!/usr/bin/env bash
# gen-acl.sh - render secrets/users.acl from conf/users.acl.example and secrets/*_password.
# Passwords never enter the ACL file in clear: only their SHA-256. A missing password file
# is generated at random (printed nowhere; read it from secrets/).
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
sec="${1:-$root/secrets}"
umask 077
mode="${SECRET_MODE:-0600}"
sha() { if command -v sha256sum >/dev/null; then sha256sum | cut -d' ' -f1; else shasum -a 256 | cut -d' ' -f1; fi; }
# ACL files accept only `user` lines: the template comments are dropped here.
out="$(grep "^user " "$root/conf/users.acl.example")"
for u in app monitor admin loader; do
  f="$sec/${u}_password"
  [ -s "$f" ] || head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$f"
  h="$(tr -d '\n' < "$f" | sha)"
  up="$(echo "$u" | tr a-z A-Z)"
  out="${out//__${up}_SHA256__/$h}"
done
printf '%s\n' "$out" > "$sec/users.acl"
chmod "$mode" "$sec"/users.acl "$sec"/*_password
