#!/usr/bin/env bash
# in-rust.sh CMD... | --build-image: run CMD in the gate image of this unit (image.lock: the official Rust image pinned by digest, plus the
# components of rust-toolchain.toml and cargo-deny pinned by hash, built once by `--build-image` from image/Dockerfile) as the invoking
# user, with resource limits. Nothing of the caller's environment reaches the container: it gets exactly the -e values below.
#   RUST_NETWORK=none|bridge  default none: the gates run with NO network (the dependencies come from the cache under .cache/cargo, filled by
#                             `make fetch`, which is one of the two callers that pass bridge; the audit is the other)
#   IN_RUST_DRY=1             validate the lock and print the docker command instead of running it
# The unit is mounted READ-ONLY at /work; .cache/ (a real directory of the unit, a symlink is refused before docker sees it) holds the dependency
# cache and is the only writable host mount, and only for RUST_NETWORK=bridge (see below), so a gate that runs code (the tests) cannot rewrite a source, a gate script, the Makefile or .git.
# target/ is a TMPFS over an empty directory of the unit: the build output lives and dies in the container (nothing a test builds can be run by a later
# gate), and the architecture test's per-case file locks need a filesystem with real flock semantics, which a Docker Desktop bind mount on macOS does
# not give (measured: the lock test fails on a bind-mounted target/ and passes on the tmpfs). The root filesystem is read-only, every capability
# dropped, no new privileges, non-root, bounded cpu / memory / pids.
# Remove only the container THIS invocation created: by the id the runtime wrote to --cidfile (it writes it only after the create succeeded),
# never by name (a name can belong to someone else's container). The cidfile lives in a private mktemp directory that no container mounts; its
# content must be exactly one line of 64 lowercase hex digits before `docker rm -f`. A signal or a timeout above this script kills only the
# docker CLIENT, so the EXIT trap (also on INT and TERM) removes the container; the trap never changes the exit code.
set -euo pipefail
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
net="${RUST_NETWORK:-none}"
case "$net" in bridge|none) ;; *) echo "in-rust: RUST_NETWORK must be bridge or none" >&2; exit 2 ;; esac
lock_get() { # <KEY>: the one value of KEY in image.lock
  local line
  line="$(grep -E "^$1=" "$unit/image.lock" || true)"
  [ "$(printf '%s\n' "$line" | grep -c .)" = 1 ] || { echo "in-rust: $1 must appear exactly once in image.lock" >&2; exit 2; }
  printf '%s' "${line#*=}"
}
base="$(lock_get BASE_IMAGE)"
[[ $base =~ ^[a-z0-9][a-z0-9./_:-]*@sha256:[0-9a-f]{64}$ ]] || { echo "in-rust: BASE_IMAGE in image.lock is not pinned by sha256 digest" >&2; exit 2; }
tag="$(lock_get IMAGE_TAG)"
[[ $tag =~ ^[a-z0-9][a-z0-9._-]*:[A-Za-z0-9._-]+$ ]] || { echo "in-rust: IMAGE_TAG in image.lock is not name:tag" >&2; exit 2; }
version="$(lock_get RUST_VERSION)"
deny_version="$(lock_get CARGO_DENY_VERSION)"
case "$(uname -m)" in
  x86_64|amd64) arch=x86_64; deny_sha="$(lock_get CARGO_DENY_SHA256_X86_64)" ;;
  aarch64|arm64) arch=aarch64; deny_sha="$(lock_get CARGO_DENY_SHA256_AARCH64)" ;;
  *) echo "in-rust: no cargo-deny archive pinned for this architecture" >&2; exit 2 ;;
esac
[[ $deny_sha =~ ^[0-9a-f]{64}$ ]] || { echo "in-rust: the cargo-deny hash in image.lock is not 64 hex digits" >&2; exit 2; }
if command -v sha256sum >/dev/null 2>&1; then dfsum="$(sha256sum <"$unit/image/Dockerfile" | cut -d' ' -f1)"
elif command -v shasum >/dev/null 2>&1; then dfsum="$(shasum -a 256 <"$unit/image/Dockerfile" | cut -d' ' -f1)"
else echo "in-rust: neither sha256sum nor shasum is available" >&2; exit 2; fi
[[ $dfsum =~ ^[0-9a-f]{64}$ ]] || { echo "in-rust: the Dockerfile hash is not 64 hex digits" >&2; exit 2; }

cidd="$(mktemp -d "${TMPDIR:-/tmp}/in-rust-cid.XXXXXX")"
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
# A signal reaches this script while the docker client runs: the client runs as a BACKGROUND job that this script `wait`s for, because a trap
# cannot run while a FOREGROUND child does. The trap passes TERM to the client (bash starts background jobs with INT ignored, so INT is passed on
# as TERM), which proxies it to the container; if the container ignores it, after 10 s this script exits and the EXIT trap removes the container.
# A second signal exits at once. stdin stays the caller's (`<&0`: a background job would otherwise get /dev/null).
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
case "$(cd "$cidd" && pwd -P)/" in "$(cd "$unit" && pwd -P)"/*) echo "in-rust: TMPDIR is inside the mounted unit; the cidfile would be writable from the container" >&2; exit 2 ;; esac

if [ "${1:-}" = "--build-image" ]; then
  [ "$#" = 1 ] || { echo "in-rust: --build-image takes no further argument" >&2; exit 2; }
  cmd=(docker build --memory 4g -t "$tag"
    --build-arg "BASE_IMAGE=$base" --build-arg "RUST_VERSION=$version" --build-arg "CARGO_DENY_VERSION=$deny_version"
    --build-arg "CARGO_DENY_ARCH=$arch" --build-arg "CARGO_DENY_SHA256=$deny_sha" --build-arg "DOCKERFILE_SHA256=$dfsum" "$unit/image")
  if [ "${IN_RUST_DRY:-}" = 1 ]; then printf '%s\n' "${cmd[*]}"; exit 0; fi
  rc=0
  run_fg "${cmd[@]}" || rc=$?
  exit "$rc"
fi
[ "$#" -ge 1 ] || { echo "usage: in-rust.sh CMD... | --build-image" >&2; exit 2; }

real_dir() { # <name>: a writable mount source must be a real directory that resolves to itself inside the unit (docker follows a symlink)
  if [ -L "$unit/$1" ] || { [ -e "$unit/$1" ] && [ ! -d "$unit/$1" ]; }; then echo "in-rust: $1/ must be a real directory" >&2; exit 2; fi
  mkdir -p "$unit/$1"
  [ "$(cd "$unit/$1" && pwd -P)" = "$(cd "$unit" && pwd -P)/$1" ] || { echo "in-rust: $1/ resolves outside the unit" >&2; exit 2; }
}
real_dir target
real_dir .cache
mkdir -p "$unit/.cache/cargo"
image="$tag"
if [ "${IN_RUST_DRY:-}" != 1 ]; then
  # the image is judged by its LABELS (what it was built from), then run by its ID: a tag moved after this check cannot swap it
  labels="$(docker image inspect "$tag" --format '{{index .Config.Labels "io.prod.service-rust.base-image"}} {{index .Config.Labels "io.prod.service-rust.cargo-deny-sha256"}} {{index .Config.Labels "io.prod.service-rust.dockerfile-sha256"}} {{.Id}}' 2>/dev/null)" || labels=""
  if [ "${labels%% *}" != "$base" ] || [ "$(printf '%s' "$labels" | cut -d' ' -f2)" != "$deny_sha" ] || [ "$(printf '%s' "$labels" | cut -d' ' -f3)" != "$dfsum" ]; then
    echo "in-rust: image $tag is missing or was not built from this image.lock and image/Dockerfile; run: gates/in-rust.sh --build-image" >&2; exit 2
  fi
  image="$(printf '%s' "$labels" | cut -d' ' -f4)"
  [[ $image =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "in-rust: the image id is not a sha256 id" >&2; exit 2; }
fi
# The dependency cache is writable ONLY for the two gates that have the network (fetch, audit: net=bridge). Every other gate runs code of the unit or
# of its dependencies (tests, build scripts); cargo does not re-hash extracted registry sources, so a source rewritten by one run would be compiled by
# the next. They get the registry READ-ONLY and a CARGO_HOME on the container's tmpfs (cargo writes its `.package-cache` lock there).
if [ "$net" = none ]; then
  cargo_env=(-e CARGO_NET_OFFLINE=true -e CARGO_HOME=/tmp/cargo-home)
  cache_mount=(-v "$unit/.cache/cargo/registry:/tmp/cargo-home/registry:ro")
  mkdir -p "$unit/.cache/cargo/registry"
else
  cargo_env=(-e CARGO_HOME=/work/.cache/cargo)
  cache_mount=(-v "$unit/.cache:/work/.cache")
fi
# shellcheck disable=SC2054  # the commas belong to --tmpfs
cmd=(docker run --rm --init --cidfile "$cidd/cid" --cpus 2 --memory 4g --pids-limit 1024 --network "$net"
  --read-only --tmpfs /tmp:exec,size=1g
  --user "$(id -u):$(id -g)" --cap-drop ALL --security-opt no-new-privileges
  -e HOME=/tmp -e CARGO_TARGET_DIR=/work/target -e CARGO_TERM_COLOR=never
  -e RUSTUP_AUTO_INSTALL=0 -e RUSTUP_TOOLCHAIN="$version" "${cargo_env[@]}"
  --tmpfs "/work/target:rw,exec,nosuid,size=3g,uid=$(id -u),gid=$(id -g),mode=0755"
  -v "$unit:/work:ro" "${cache_mount[@]}" -w /work "$image" "$@")
if [ "${IN_RUST_DRY:-}" = 1 ]; then printf '%s\n' "${cmd[*]}"; exit 0; fi
rc=0
run_fg "${cmd[@]}" || rc=$?
exit "$rc"
