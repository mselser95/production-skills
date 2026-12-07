#!/usr/bin/env bash
# image.sh: build the runtime stage from image.lock and require a non-root user. Prints the image size.
set -euo pipefail
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
val() { sed -n "s/^$1=//p" "$unit/image.lock"; }
tag="php-unit-runtime:check"
docker build -q --target runtime --build-arg "PHP_IMAGE=$(val PHP_IMAGE)" --build-arg "COMPOSER_IMAGE=$(val COMPOSER_IMAGE)" -t "$tag" -f "$unit/Dockerfile" "$unit" >/dev/null
uid="$(docker run --rm --entrypoint id "$tag" -u)"
[ "$uid" != 0 ] || { echo "image: the runtime image runs as root" >&2; docker rmi "$tag" >/dev/null; exit 1; }
echo "image: runs as uid $uid, $(docker image inspect "$tag" --format '{{.Size}}') bytes"
docker rmi "$tag" >/dev/null
