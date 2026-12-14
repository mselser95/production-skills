#!/usr/bin/env bash
# grype-db-bump.sh -- bump scripts/grype-db.pin to anchore's current v6 DB, deliberately: it reads the listing
# (https://grype.anchore.io/databases/v6/latest.json: path, checksum, built), downloads the archive, requires the
# download to hash to the listing's checksum, and only then rewrites the pin. Commit the result; CI scans against it.
# Usage: grype-db-bump.sh [--dry-run]     exit 0 | 1 (checksum mismatch / bad listing) | 2 (usage)
# provenance: candidate (ttl 2027-06-30) -- pinning: false.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
pin="${GRYPE_DB_PIN_FILE:-$here/grype-db.pin}"; base="${GRYPE_DB_LISTING_BASE:-https://grype.anchore.io/databases/v6}"
dry=0; [[ "${1:-}" == --dry-run ]] && dry=1
command -v jq >/dev/null || { echo "grype-db-bump: jq is required" >&2; exit 2; }
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
curl -sSfL --retry 3 -o "$work/latest.json" "$base/latest.json"
path="$(jq -r '.path' "$work/latest.json")"; sum="$(jq -r '.checksum | sub("^sha256:"; "")' "$work/latest.json")"; built="$(jq -r '.built[0:10]' "$work/latest.json")"
[[ "$path" =~ ^[A-Za-z0-9._:-]+\.tar\.zst$ && "$sum" =~ ^[0-9a-f]{64}$ && "$built" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "grype-db-bump: unusable listing: $(head -c 300 "$work/latest.json")" >&2; exit 1; }
curl -sSfL --retry 3 -o "$work/db.tar.zst" "$base/$path"
if command -v sha256sum >/dev/null; then chk=(sha256sum -c -); else chk=(shasum -a 256 -c -); fi
echo "$sum  $work/db.tar.zst" | "${chk[@]}" >/dev/null 2>&1 || { echo "grype-db-bump: the download does not hash to the listing's checksum $sum" >&2; exit 1; }
echo "grype-db-bump: $path sha256 $sum built $built"
[[ $dry -eq 1 ]] && exit 0
sed -i.bak -e "s|^GRYPE_DB_URL=.*|GRYPE_DB_URL=$base/$path|" -e "s|^GRYPE_DB_SHA256=.*|GRYPE_DB_SHA256=$sum|" -e "s|^GRYPE_DB_BUILT=.*|GRYPE_DB_BUILT=$built|" "$pin" && rm -f "$pin.bak"
echo "grype-db-bump: $pin updated; also move the CALENDAR line in scripts/forward-clock-suites.txt to $built + 30 days"
