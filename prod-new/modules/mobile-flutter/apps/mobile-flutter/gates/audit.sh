#!/usr/bin/env bash
# audit.sh [--control]: scan pubspec.lock against the OSV advisory database (osv-scanner, which supports pubspec.lock) in the image pinned by
# digest in image.lock. THE ONE GATE THAT NEEDS NETWORK AFTER `pub get`: it asks api.osv.dev, so it runs only where the advisory database can
# be reached, and a run that cannot reach it FAILS (it never reports clean). --control scans a lock file that holds a package version with a
# known advisory (archive 3.3.7) and passes only when the scanner reports it: the red control of the gate.
# Exit: 0 clean (control: the advisory was found), 1 findings (control: not found), 2 cannot run.
set -euo pipefail
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
image="$(sed -n 's/^OSV_IMAGE=\(.*\)$/\1/p' "$unit/image.lock" | head -n 1)"
if ! printf '%s' "$image" | grep -Eq '^[a-z0-9][a-z0-9./_:-]*@sha256:[0-9a-f]{64}$'; then
  echo "audit: OSV_IMAGE in image.lock is not pinned by sha256 digest" >&2; exit 2
fi
control=0
case "${1:-}" in "") ;; --control) control=1 ;; *) echo "usage: audit.sh [--control]" >&2; exit 2 ;; esac
lock="$unit/pubspec.lock"
[ "$control" = 0 ] || lock="$unit/gates/audit-control/pubspec.lock"
[ -f "$lock" ] || { echo "audit: $lock not found" >&2; exit 2; }
name="${IN_FLUTTER_NAME:+${IN_FLUTTER_NAME}-audit}"
if [ -n "$name" ] && ! printf '%s' "$name" | grep -Eq '^[a-z0-9][a-z0-9_.-]{0,62}$'; then echo "audit: bad container name" >&2; exit 2; fi
cidd="$(mktemp -d "${TMPDIR:-/tmp}/audit-cid.XXXXXX")"
cleanup() {
  local id
  id="$(cat "$cidd/cid" 2>/dev/null || true)"
  if [[ $id =~ ^[0-9a-f]{64}$ ]]; then docker rm -f "$id" >/dev/null 2>&1 || true; fi
  rm -rf "$cidd" || true
}
trap cleanup EXIT
case "$(cd "$cidd" && pwd -P)/" in "$(cd "$unit" && pwd -P)"/*) echo "audit: TMPDIR is inside the unit" >&2; exit 2 ;; esac
args=(docker run --rm --init --cidfile "$cidd/cid" --network bridge --cpus 1 --memory 1g --pids-limit 256 --user "$(id -u):$(id -g)" --cap-drop ALL --security-opt no-new-privileges
  -v "$lock:/scan/pubspec.lock:ro")
[ -z "$name" ] || args+=(--name "$name")
args+=("$image" scan source --lockfile /scan/pubspec.lock --format table)
if [ "${IN_FLUTTER_DRY:-}" = 1 ]; then printf '%s\n' "${args[*]}"; exit 0; fi
rc=0
out="$("${args[@]}" 2>&1)" || rc=$?
printf '%s\n' "$out" | tail -n 25
if [ "$control" = 1 ]; then
  if [ "$rc" = 1 ] && printf '%s' "$out" | grep -q 'GHSA-9v85-q87q-g4vg'; then echo "audit control: the known advisory was reported (ok)"; exit 0; fi
  echo "audit control: the known advisory was NOT reported (rc=$rc): the audit gate cannot be trusted" >&2; exit 1
fi
case "$rc" in 0) echo "audit: no known advisory in pubspec.lock" ;; 1) echo "audit: advisories found" >&2; exit 1 ;; *) echo "audit: the scanner could not run or reach the database (rc=$rc)" >&2; exit 2 ;; esac
