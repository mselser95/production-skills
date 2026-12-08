#!/usr/bin/env bash
# in-toolchain.sh [--fix] clang|gcc CMD...: runs CMD in the pinned toolchain image (image.lock CLANG_IMAGE or GCC_IMAGE) with the
# unit mounted READ-ONLY at /work and only build/ (the build's own directory, outside any source and outside .git)
# writable. A gate cannot change a source file or anything under .git (a single-unit repo's unit IS the repository root,
# and the toolchain image is a community image). Every host directory mounted writable (build/, and in fix mode src/, tests/
# and fuzz/) must be a REAL directory of the unit: a symlink there (a committed `build -> .` would hand the whole repository,
# .git included, to the image) is refused before docker sees it. Rewriting sources is an explicit, separate mode: the first
# argument `--fix` additionally mounts src/, tests/ and fuzz/ writable (only `make fmt` passes it; an IN_TOOLCHAIN_FIX in the
# environment is refused, so a developer's shell cannot turn it on for every gate); .git, gates/ and every build file stay
# read-only in that mode too. No network at all (the unit has no dependency to fetch), non-root, read-only root filesystem,
# every capability dropped, no new privileges, bounded cpu / memory / pids. No privilege is added for any gate: a
# sanitizer or fuzzer that needs one is reported, not granted.
# The caller's environment does not reach the build: the container gets exactly HOME, CC and CXX.
#   CPP_USER=U:G       the user to run as (default: the caller's uid:gid)
#   IN_TOOLCHAIN_NAME=N name the container (so a caller can remove exactly its own)
#   IN_TOOLCHAIN_DRY=1  validate and print the docker command instead of running it
#   IN_TOOLCHAIN_ENV=K=V,K=V  extra KEY=VALUE pairs for the container (sanitizer runtime options); keys A-Z_ only
set -euo pipefail
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fix=0
if [ "${1:-}" = "--fix" ]; then fix=1; shift; fi
[ -z "${IN_TOOLCHAIN_FIX+x}" ] || { echo "in-toolchain: IN_TOOLCHAIN_FIX is not read; fix mode is the --fix argument, passed by make fmt only" >&2; exit 2; }
which="${1:-}"
case "$which" in
  clang) key=CLANG_IMAGE; cc=clang; cxx=clang++ ;;
  gcc) key=GCC_IMAGE; cc=gcc; cxx=g++ ;;
  *) echo "usage: in-toolchain.sh [--fix] clang|gcc CMD..." >&2; exit 2 ;;
esac
shift
[ "$#" -ge 1 ] || { echo "in-toolchain: no command" >&2; exit 2; }
line="$(grep -E "^${key}=" "$unit/image.lock" || true)"
[ "$(printf '%s\n' "$line" | grep -c .)" = 1 ] || { echo "in-toolchain: ${key} must appear exactly once in image.lock" >&2; exit 2; }
image="${line#*=}"
[[ $image =~ ^[a-z0-9][a-z0-9./_:-]*@sha256:[0-9a-f]{64}$ ]] || { echo "in-toolchain: ${key} is not digest-pinned" >&2; exit 2; }
case "${IN_TOOLCHAIN_NAME:-x}" in *[!A-Za-z0-9_.-]*) echo "in-toolchain: IN_TOOLCHAIN_NAME has a character outside [A-Za-z0-9_.-]" >&2; exit 2 ;; esac
extra=()
# a writable mount source must be a real directory that resolves to itself inside the unit: docker follows a symlink in the source
real_dir() {
  if [ -L "$unit/$1" ] || { [ -e "$unit/$1" ] && [ ! -d "$unit/$1" ]; }; then echo "in-toolchain: $1/ must be a real directory" >&2; exit 2; fi
  [ "$(cd "$unit/$1" && pwd -P)" = "$(cd "$unit" && pwd -P)/$1" ] || { echo "in-toolchain: $1/ resolves outside the unit" >&2; exit 2; }
}
if [ -L "$unit/build" ] || { [ -e "$unit/build" ] && [ ! -d "$unit/build" ]; }; then echo "in-toolchain: build/ must be a real directory" >&2; exit 2; fi
mkdir -p "$unit/build"
real_dir build
mounts=(-v "$unit:/work:ro" -v "$unit/build:/work/build")
if [ "$fix" = 1 ]; then
  for d in src tests fuzz; do real_dir "$d"; mounts+=(-v "$unit/$d:/work/$d"); done
fi
if [ -n "${IN_TOOLCHAIN_ENV:-}" ]; then
  IFS=',' read -r -a pairs <<<"$IN_TOOLCHAIN_ENV"
  for p in "${pairs[@]}"; do
    [[ $p =~ ^[A-Z_]+=[A-Za-z0-9_.:=/-]*$ ]] || { echo "in-toolchain: IN_TOOLCHAIN_ENV entry is not KEY=VALUE" >&2; exit 2; }
    extra+=(-e "$p")
  done
fi
# shellcheck disable=SC2054
cmd=(docker run --rm ${IN_TOOLCHAIN_NAME:+--name "$IN_TOOLCHAIN_NAME"} --cpus 2 --memory 4g --pids-limit 512
  --network none --read-only --tmpfs /tmp:exec,size=1g
  --cap-drop ALL --security-opt no-new-privileges
  --user "${CPP_USER:-$(id -u):$(id -g)}"
  -e HOME=/tmp -e "CC=$cc" -e "CXX=$cxx" ${extra[@]+"${extra[@]}"}
  "${mounts[@]}" -w /work "$image" "$@")
if [ -n "${IN_TOOLCHAIN_DRY:-}" ]; then printf '%q ' "${cmd[@]}"; echo; exit 0; fi
exec "${cmd[@]}"
