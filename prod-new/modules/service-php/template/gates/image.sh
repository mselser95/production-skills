#!/usr/bin/env bash
# image.sh: build the runtime stage from image.lock and require a non-root user. Prints the image size.
set -euo pipefail
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
val() { sed -n "s/^$1=//p" "$unit/image.lock"; }
# Remove only what THIS run created. The container: by the id `docker run --cidfile` wrote (only after the create succeeded), never by
# name, from a private mktemp directory that nothing mounts, validated as one line of 64 lowercase hex digits before `docker rm -f`.
# The image: the one THIS run built, by the id its build wrote to --iidfile or, for a build cut short by a signal, by the label only this run
# puts on its build (never by name or tag, never prune), under a tag unique to this run (the mktemp suffix). The trap (also INT and TERM) never changes the exit code; $cidd is this script's own mktemp path.
cidd="$(mktemp -d "${TMPDIR:-/tmp}/image-cid.XXXXXX")"
tag="php-unit-runtime:check-${cidd##*.}"
lab="pskl.run=${cidd##*.}"
cleanup() {
  local id ids img seen=""
  if [ -s "$cidd/cid" ] && id="$(cat "$cidd/cid" 2>/dev/null)" && [[ $id =~ ^[0-9a-f]{64}$ ]]; then docker rm -f "$id" >/dev/null 2>&1 || true; fi
  # the images THIS run built: by the id its build wrote to --iidfile, and by the label only this run puts on its build (a build cut short
  # before it wrote the file); validated as an image id, never by name or tag, never `prune`
  ids="$(cat "$cidd/iid" 2>/dev/null) $(docker image ls -q --no-trunc --filter "label=$lab" 2>/dev/null)"
  for img in $ids; do
    case " $seen " in *" $img "*) continue ;; esac   # the id file and the label name the same image: remove it once
    seen="$seen $img"
    if [[ $img =~ ^sha256:[0-9a-f]{64}$ ]]; then docker rmi "$img" >/dev/null 2>&1 || true; fi
  done
  rm -rf "$cidd" || true
}
trap cleanup EXIT
# A signal reaches this script while the docker client runs: the client runs as a BACKGROUND job that this script `wait`s for, because a trap
# cannot run while a FOREGROUND child does (the signal would be held until the container finished, and lost to a KILL). The trap passes TERM
# to the client (bash starts background jobs with INT ignored, so INT is passed on as TERM), which proxies it to the container; if the
# container ignores it, after 10 s this script exits and the EXIT trap removes the container by id. A second signal exits at once. stdin stays
# the caller's (`<&0`: a background job would otherwise get /dev/null).
child=""
run_fg() { # <command...>: run it as a background job and wait for it
  "$@" <&0 &
  child=$!
  local r=0
  wait "$child" || r=$?
  child=""
  return "$r"
}
on_signal() { # <exit code>: pass TERM to the client, give it up to 10 s, then exit (the EXIT trap removes the container)
  # shellcheck disable=SC2064  # expanded NOW on purpose: the first signal's exit code
  trap "exit $1" TERM INT   # a second signal exits at once (still through the EXIT trap), with the first signal's code: 143 after TERM, 130 after INT
  if [ -n "$child" ]; then
    kill -s TERM "$child" 2>/dev/null || true
    for _ in $(seq 1 50); do kill -0 "$child" 2>/dev/null || break; sleep 0.2; done
  fi
  exit "$1"
}
trap 'on_signal 143' TERM
trap 'on_signal 130' INT
if docker image inspect "$tag" >/dev/null 2>&1; then echo "image: the image tag $tag already exists; refusing to build over it" >&2; exit 1; fi
run_fg docker build -q --target runtime --build-arg "PHP_IMAGE=$(val PHP_IMAGE)" --build-arg "COMPOSER_IMAGE=$(val COMPOSER_IMAGE)" -t "$tag" --label "$lab" --iidfile "$cidd/iid" -f "$unit/Dockerfile" "$unit" >/dev/null
run_fg docker run --rm --cidfile "$cidd/cid" --entrypoint id "$tag" -u >"$cidd/uid"
uid="$(cat "$cidd/uid")"
[ "$uid" != 0 ] || { echo "image: the runtime image runs as root" >&2; exit 1; }
echo "image: runs as uid $uid, $(docker image inspect "$tag" --format '{{.Size}}') bytes"
