#!/usr/bin/env bash
# image.sh: build the runtime stage from image.lock and require a non-root user. Prints the image size.
set -euo pipefail
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
val() { sed -n "s/^$1=//p" "$unit/image.lock"; }
# Remove only what THIS run created. The container: by the id `docker run --cidfile` wrote (only after the create succeeded), never by
# name, from a private mktemp directory that nothing mounts, validated as one line of 64 lowercase hex digits before `docker rm -f`.
# The image: only after THIS run's build succeeded, under a tag unique to this run (the mktemp suffix), so no other run's image or tag
# is ever touched. The trap (also INT and TERM) never changes the exit code; $cidd is this script's own mktemp path.
cidd="$(mktemp -d "${TMPDIR:-/tmp}/image-cid.XXXXXX")"
tag="php-unit-runtime:check-${cidd##*.}"
built=0
cleanup() {
  local id
  if [ -s "$cidd/cid" ] && id="$(cat "$cidd/cid" 2>/dev/null)" && [[ $id =~ ^[0-9a-f]{64}$ ]]; then docker rm -f "$id" >/dev/null 2>&1 || true; fi
  if [ "$built" = 1 ]; then docker rmi "$tag" >/dev/null 2>&1 || true; fi
  rm -rf "$cidd" || true
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
docker build -q --target runtime --build-arg "PHP_IMAGE=$(val PHP_IMAGE)" --build-arg "COMPOSER_IMAGE=$(val COMPOSER_IMAGE)" -t "$tag" -f "$unit/Dockerfile" "$unit" >/dev/null
built=1
uid="$(docker run --rm --cidfile "$cidd/cid" --entrypoint id "$tag" -u)"
[ "$uid" != 0 ] || { echo "image: the runtime image runs as root" >&2; exit 1; }
echo "image: runs as uid $uid, $(docker image inspect "$tag" --format '{{.Size}}') bytes"
