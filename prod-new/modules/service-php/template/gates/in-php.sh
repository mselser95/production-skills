#!/usr/bin/env bash
# in-php.sh <command...>: run a command in the pinned PHP image (image.lock PHP_IMAGE, `dev` stage of the
# Dockerfile: the production base plus mbstring and Composer), with the unit mounted at /app. PHP_NATIVE=1
# runs the command in the current environment instead (CI inside an equivalent container).
# IN_PHP_NETWORK=none proves a step needs no network. Image values are validated, never sourced.
set -euo pipefail
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Environment is configuration for PHP and Composer (PHP_INI_SCAN_DIR, PHPRC, COMPOSER_*, XDEBUG_*): the native path hands
# the command ONLY the names below (everything else is cleared); the docker path passes no host variable into the container.
case "${PHP_NATIVE:-0}" in
  0) ;;
  1) exec env -i PATH="$PATH" HOME="${HOME:-/tmp}" COMPOSER_HOME="${COMPOSER_HOME:-/tmp/composer}" TMPDIR="${TMPDIR:-/tmp}" LANG=C.UTF-8 "$@" ;;
  *) echo "in-php: PHP_NATIVE must be 0 or 1" >&2; exit 2 ;;
esac
lockval() {
  local v
  v="$(sed -n "s/^$1=//p" "$unit/image.lock")"
  [[ "$(grep -c "^$1=" "$unit/image.lock")" = 1 && "$v" =~ ^[a-z0-9][a-z0-9./_:-]*@sha256:[0-9a-f]{64}$ ]] || { echo "in-php: $1 in image.lock is not a single pinned reference" >&2; exit 2; }
  printf '%s' "$v"
}
php_image="$(lockval PHP_IMAGE)"; composer_image="$(lockval COMPOSER_IMAGE)"
case "${IN_PHP_NETWORK:-bridge}" in bridge | none) ;; *) echo "in-php: IN_PHP_NETWORK must be bridge or none" >&2; exit 2 ;; esac
sum="$( (cat "$unit/Dockerfile" "$unit/image.lock" | { shasum -a 256 2>/dev/null || sha256sum; }) | cut -c1-12)"
tag="php-unit-dev:$sum"
[ -z "${IN_PHP_DRY:-}" ] || { echo "$tag $php_image $composer_image"; exit 0; }
docker image inspect "$tag" >/dev/null 2>&1 || docker build -q --target dev --build-arg "PHP_IMAGE=$php_image" --build-arg "COMPOSER_IMAGE=$composer_image" -t "$tag" -f "$unit/Dockerfile" "$unit" >/dev/null
# Remove only the container THIS invocation created: by the id the runtime wrote to --cidfile (only after the create succeeded), never by
# name (a name can belong to someone else's container). The cidfile lives in a private mktemp directory that no container mounts (code in
# the container can write to the mounted unit, not here) and its content must be exactly one line of 64 lowercase hex digits before
# `docker rm -f`. A signal or timeout above this script kills only the docker CLIENT, so the exit trap (also INT and TERM) removes the
# container; the trap never changes the exit code. $cidd is this script's own mktemp path.
cidd="$(mktemp -d "${TMPDIR:-/tmp}/in-php-cid.XXXXXX")"
rm_created() { # <cidfile>: remove the container THIS run created, by the id the runtime wrote there
  local id
  id="$(cat "$1" 2>/dev/null)" || return 0
  if [[ $id =~ ^[0-9a-f]{64}$ ]]; then docker rm -f "$id" >/dev/null 2>&1 || true; fi
}
cleanup() {
  [ ! -s "$cidd/cid" ] || rm_created "$cidd/cid"
  rm -rf "$cidd" || true
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
case "$(cd "$cidd" && pwd -P)/" in "$(cd "$unit" && pwd -P)"/*) echo "in-php: TMPDIR is inside the mounted unit; the cidfile would be writable from the container" >&2; exit 2 ;; esac
rc=0
docker run --rm --init --cidfile "$cidd/cid" --cpus "${IN_PHP_CPUS:-2}" --memory "${IN_PHP_MEM:-2g}" --pids-limit 512 --cap-drop ALL --security-opt no-new-privileges \
  --network "${IN_PHP_NETWORK:-bridge}" --user "$(id -u):$(id -g)" -e HOME=/tmp -e COMPOSER_HOME=/tmp/composer ${INFECTION_TIMEOUT:+-e INFECTION_TIMEOUT="$INFECTION_TIMEOUT"} \
  -v "$unit:/app" -w /app "$tag" "$@" || rc=$?
exit "$rc"
