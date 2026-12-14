#!/usr/bin/env bash
# grype-db-pin.sh -- the pinned grype vulnerability DB, by content (scripts/grype-db.pin).
#   grype-db-pin.sh sha                  print the pinned archive sha256 (the CI cache key)
#   grype-db-pin.sh prepare DIR VULN_SCAN
#       make DIR a ready GRYPE_DB_CACHE_DIR: a DIR whose marker names the pinned sha256 is used as is (cache hit);
#       otherwise the archive is downloaded, hashed (a different hash = exit 1, nothing imported) and imported
#       offline with `grype db import`, then the marker is written. grype itself is installed for the import from
#       the version and sha256 pinned in VULN_SCAN (the template's vuln-scan.sh), so the pin lives in one place.
# The scans then run with GRYPE_DB_AUTO_UPDATE=false (no network, no newer DB) and GRYPE_DB_VALIDATE_AGE=false (a pinned
# DB is older than grype's 5-day default by design; scripts/grype-db-age.sh owns staleness instead).
# Docs: grype README, "Offline and air-gapped environments" (https://github.com/anchore/grype#offline-and-air-gapped-environments):
# `grype db list` / the listing gives a DB archive URL + checksum, `grype db import <archive>` loads it, and
# GRYPE_DB_AUTO_UPDATE=false stops grype from fetching on its own.
# provenance: candidate (ttl 2027-06-30) -- pinning: false; the marker-in-cache-dir is the hypothesis that a cache hit needs no re-hash.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
pin="${GRYPE_DB_PIN_FILE:-$here/grype-db.pin}"
get() { sed -n "s/^$1=//p" "$pin" | head -1; }
url="$(get GRYPE_DB_URL)"; want="$(get GRYPE_DB_SHA256)"
[[ "$url" =~ ^https://[^[:space:]]+\.tar\.zst$ ]] || { echo "grype-db-pin: bad GRYPE_DB_URL in $pin" >&2; exit 2; }
[[ "$want" =~ ^[0-9a-f]{64}$ ]] || { echo "grype-db-pin: bad GRYPE_DB_SHA256 in $pin" >&2; exit 2; }
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }
case "${1:-}" in
  sha) echo "$want" ;;
  prepare)
    dir="${2:?prepare DIR VULN_SCAN}"; vs="${3:?prepare DIR VULN_SCAN}"
    if [[ "$(cat "$dir/pinned.sha256" 2>/dev/null)" == "$want" && -s "$dir/6/vulnerability.db" ]]; then
      echo "grype-db-pin: cache hit, DB $want"; exit 0
    fi
    work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
    rm -rf "$dir"; mkdir -p "$dir"
    curl -sSfL --retry 3 -o "$work/db.tar.zst" "$url"
    have="$(sha256 "$work/db.tar.zst")"
    [[ "$have" == "$want" ]] || { echo "grype-db-pin: the DB archive hashes to $have, the pin says $want: refusing to import it" >&2; exit 1; }
    if [[ -z "${GRYPE_DB_PIN_GRYPE:-}" ]]; then
      gv="$(sed -n 's/^GRYPE_VERSION=//p' "$vs" | head -1)"; gs="$(sed -n 's/^GRYPE_SHA256=//p' "$vs" | head -1)"
      [[ -n "$gv" && "$gs" =~ ^[0-9a-f]{64}$ ]] || { echo "grype-db-pin: no grype pin in $vs" >&2; exit 2; }
      curl -sSfL --retry 3 -o "$work/grype.tgz" "https://github.com/anchore/grype/releases/download/v$gv/grype_${gv}_linux_amd64.tar.gz"
      echo "$gs  $work/grype.tgz" | sha256sum -c - >&2
      tar -xzf "$work/grype.tgz" -C "$work" grype; GRYPE_DB_PIN_GRYPE="$work/grype"
    fi
    GRYPE_DB_CACHE_DIR="$dir" GRYPE_DB_AUTO_UPDATE=false "$GRYPE_DB_PIN_GRYPE" db import "$work/db.tar.zst"
    [[ -s "$dir/6/vulnerability.db" ]] || { echo "grype-db-pin: the import left no DB in $dir" >&2; exit 1; }
    echo "$want" >"$dir/pinned.sha256"; echo "grype-db-pin: imported DB $want" ;;
  *) echo "usage: grype-db-pin.sh sha | prepare DIR VULN_SCAN" >&2; exit 2 ;;
esac
