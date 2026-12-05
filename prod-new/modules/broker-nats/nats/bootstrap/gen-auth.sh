#!/usr/bin/env bash
# Render secrets/auth.conf (bcrypt hashes) and secrets/{app,admin,sys}_password (plaintext, 0600)
# from nats/auth.json with scripts/nats-gen-conf.py, so the permissions that run are the reviewed,
# generated ones. Usage: bash bootstrap/gen-auth.sh [outdir]   (default: ./secrets).
# Needs docker (pinned natscli, for bcrypt) and python3. Passwords come from /dev/urandom and are
# never printed. Refuses to overwrite.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
gen="$here/../scripts/nats-gen-conf.py"
out=${1:-$here/secrets}
lock() { sed -n "s/^$1[[:space:]]*=[[:space:]]*//p" "$here/image.lock" | head -n1; }
img="$(lock cli.image):$(lock cli.tag)@$(lock cli.digest)"
mkdir -p "$out"
[ -e "$out/auth.conf" ] && { echo "gen-auth: $out/auth.conf exists; remove it to rotate" >&2; exit 1; }
umask 077
users=$(python3 -I "$gen" users "$here/.." | sed 's/^[A-Z]*://')
map="$out/.hashes.json.tmp"; printf '{' > "$map"; sep=""
for u in $users; do
  pw=$(head -c 24 /dev/urandom | base64 | tr -d '+/=\n')
  printf '%s' "$pw" > "$out/${u}_password"
  h=$(docker run --rm --cpus 1 --memory 256m --pids-limit 100 "$img" nats server passwd -p "$pw" | tr -d '\r\n')
  printf '%s"%s": "%s"' "$sep" "$u" "$h" >> "$map"; sep=", "
done
printf '}' >> "$map"
python3 -I "$gen" auth "$here/.." --hashes "$map" > "$out/auth.conf.tmp"
rm -f "$map"; mv "$out/auth.conf.tmp" "$out/auth.conf"
# Owner-only: the bcrypt hashes are crackable offline, so nothing here is group/world readable. The
# server container must run as THIS uid (compose NATS_UID/NATS_GID).
chmod 700 "$out"; chmod 600 "$out/auth.conf" "$out"/*_password
echo "gen-auth: wrote $out/auth.conf and the password files for: $(echo $users)"
