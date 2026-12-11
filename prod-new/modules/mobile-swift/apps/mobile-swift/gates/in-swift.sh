#!/usr/bin/env bash
# in-swift.sh CMD...: run CMD inside the official Swift image pinned by DIGEST in image.lock (parsed, never sourced), as the
# invoking user, with resource limits, NO network by default, the sources mounted READ-ONLY at /src and a separate writable
# build directory at /build. IN_SWIFT_DRY=1 validates and prints the docker command without running it.
#   SWIFT_NETWORK=none|bridge   default none (zero dependencies means nothing to fetch; `bridge` is for the step that adds the first one)
#   SWIFT_BUILD_DIR=PATH        the writable build directory on the host (default: .cache/swift next to the sources, git-ignored)
#   IN_SWIFT_NAME=PREFIX        optional container name prefix (the pid is appended); removal is NEVER by name
set -euo pipefail
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
net="${SWIFT_NETWORK:-none}"
case "$net" in bridge|none) ;; *) echo "in-swift: SWIFT_NETWORK must be none or bridge" >&2; exit 2 ;; esac
image="$(sed -n 's/^SWIFT_IMAGE=\(.*\)$/\1/p' "$unit/image.lock")"
if ! printf '%s' "$image" | grep -Eq '^[a-z0-9][a-z0-9./_:-]*@sha256:[0-9a-f]{64}$'; then
  echo "in-swift: SWIFT_IMAGE in image.lock is not pinned by sha256 digest" >&2; exit 2
fi
build="${SWIFT_BUILD_DIR:-$unit/.cache/swift}"
mkdir -p "$build"
build="$(cd "$build" && pwd -P)"
name_args=()
if [ -n "${IN_SWIFT_NAME:-}" ]; then
  if ! printf '%s' "$IN_SWIFT_NAME" | grep -Eq '^[a-z0-9][a-z0-9_.-]{0,40}$'; then echo "in-swift: bad IN_SWIFT_NAME" >&2; exit 2; fi
  name_args=(--name "${IN_SWIFT_NAME}-$$")
fi
# Remove only the container THIS invocation created: by the id the runtime wrote to --cidfile, never by name. The cidfile lives in a
# private mktemp directory that no container mounts; its content must be exactly one line of 64 lowercase hex digits before
# `docker rm -f`. A signal or timeout above this script kills only the docker CLIENT, so the exit trap (also INT and TERM) removes the
# container; the trap never changes the exit code.
cidd="$(mktemp -d "${TMPDIR:-/tmp}/in-swift-cid.XXXXXX")"
rm_created() { # <cidfile>
  local id
  id="$(cat "$1" 2>/dev/null)" || return 0
  if [[ $id =~ ^[0-9a-f]{64}$ ]]; then docker rm -f "$id" >/dev/null 2>&1 || true; fi
}
cleanup() {
  [ ! -s "$cidd/cid" ] || rm_created "$cidd/cid"
  rm -rf "$cidd" || true
}
trap cleanup EXIT
child=""
run_fg() { # the client runs as a background job that this script waits for, so a trap can run while it does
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
case "$(cd "$cidd" && pwd -P)/" in "$(cd "$unit" && pwd -P)"/*) echo "in-swift: TMPDIR is inside the mounted unit; the cidfile would be writable from the container" >&2; exit 2 ;; esac
cmd=(docker run --rm --init --cidfile "$cidd/cid" ${name_args[@]+"${name_args[@]}"} --cpus 2 --memory 6g --pids-limit 1024 --network "$net"
  --user "$(id -u):$(id -g)" --cap-drop ALL --security-opt no-new-privileges
  -e HOME=/build/home -e TMPDIR=/build/tmp -e SWIFTPM_ENABLE_PLUGINS=0
  -v "$unit:/src:ro" -v "$build:/build" -w /src "$image" "$@")
if [ "${IN_SWIFT_DRY:-}" = 1 ]; then printf '%s\n' "${cmd[*]}"; exit 0; fi
mkdir -p "$build/home" "$build/tmp"
rc=0
run_fg "${cmd[@]}" || rc=$?
exit "$rc"
