#!/usr/bin/env bash
# in-toolchain.sh clang|gcc CMD...: runs CMD in the pinned toolchain image (image.lock CLANG_IMAGE or GCC_IMAGE) with the
# unit mounted READ-ONLY at /work and only build/ (the build's own directory, outside any source and outside .git)
# writable. A gate cannot change a source file or anything under .git (a single-unit repo's unit IS the repository root,
# and the toolchain image is a community image). Rewriting sources is an explicit, separate mode: IN_TOOLCHAIN_FIX=1
# additionally mounts src/, tests/ and fuzz/ writable (used only by `make fmt`); .git, gates/ and every build file stay
# read-only in that mode too. No network at all (the unit has no dependency to fetch), non-root, read-only root filesystem,
# every capability dropped, no new privileges, bounded cpu / memory / pids. No privilege is added for any gate: a
# sanitizer or fuzzer that needs one is reported, not granted.
# The caller's environment does not reach the build: the container gets exactly HOME, CC and CXX.
#   CPP_USER=U:G       the user to run as (default: the caller's uid:gid)
#   IN_TOOLCHAIN_FIX=1  also mount src/, tests/ and fuzz/ read-write (format-fix mode; never used by a gate)
#   IN_TOOLCHAIN_NAME=N name the container (so a caller can remove exactly its own)
#   IN_TOOLCHAIN_DRY=1  validate and print the docker command instead of running it
#   IN_TOOLCHAIN_ENV=K=V,K=V  extra KEY=VALUE pairs for the container (sanitizer runtime options); keys A-Z_ only
set -euo pipefail
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
which="${1:-}"
case "$which" in
  clang) key=CLANG_IMAGE; cc=clang; cxx=clang++ ;;
  gcc) key=GCC_IMAGE; cc=gcc; cxx=g++ ;;
  *) echo "usage: in-toolchain.sh clang|gcc CMD..." >&2; exit 2 ;;
esac
shift
[ "$#" -ge 1 ] || { echo "in-toolchain: no command" >&2; exit 2; }
line="$(grep -E "^${key}=" "$unit/image.lock" || true)"
[ "$(printf '%s\n' "$line" | grep -c .)" = 1 ] || { echo "in-toolchain: ${key} must appear exactly once in image.lock" >&2; exit 2; }
image="${line#*=}"
[[ $image =~ ^[a-z0-9][a-z0-9./_:-]*@sha256:[0-9a-f]{64}$ ]] || { echo "in-toolchain: ${key} is not digest-pinned" >&2; exit 2; }
case "${IN_TOOLCHAIN_NAME:-x}" in *[!A-Za-z0-9_.-]*) echo "in-toolchain: IN_TOOLCHAIN_NAME has a character outside [A-Za-z0-9_.-]" >&2; exit 2 ;; esac
extra=()
mkdir -p "$unit/build"
mounts=(-v "$unit:/work:ro" -v "$unit/build:/work/build")
case "${IN_TOOLCHAIN_FIX:-0}" in
  0) ;;
  1) for d in src tests fuzz; do mounts+=(-v "$unit/$d:/work/$d"); done ;;
  *) echo "in-toolchain: IN_TOOLCHAIN_FIX must be 0 or 1" >&2; exit 2 ;;
esac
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
