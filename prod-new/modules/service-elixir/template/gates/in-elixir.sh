#!/usr/bin/env bash
# in-elixir.sh CMD...: runs CMD in the pinned Elixir image (image.lock ELIXIR_IMAGE) with the unit mounted at /work.
# Non-root, read-only root filesystem, no capabilities, bounded cpu / memory / pids, a persistent Mix and Hex home under
# .mix-home/ (the dependency cache: Hex checks every package against the checksums in mix.lock).
# ENVIRONMENT IS CONFIGURATION for Mix and the VM (MIX_*, HEX_*, ERL_*, ELIXIR_*): nothing of the caller's environment
# reaches the build. The docker path forwards exactly HOME, MIX_HOME, HEX_HOME, MIX_ENV and HEX_OFFLINE; the native path
# runs under `env -i` with an allowlist.
#   ELIXIR_NATIVE=1   skip docker (CI already inside the Elixir image)
#   ELIXIR_OFFLINE=1  run with --network none and HEX_OFFLINE=1: only the cached, locked dependencies can be used
#   ELIXIR_USER=U:G   the user to run as (default: the caller's uid:gid)
#   MIX_ENV=ENV       dev (default), test or prod
#   IN_ELIXIR_NAME=N  name the container (so a caller can remove exactly its own)
#   IN_ELIXIR_DRY=1   validate and print the docker command instead of running it
set -euo pipefail
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
case "${ELIXIR_NATIVE:-0}" in 0|1) ;; *) echo "in-elixir: ELIXIR_NATIVE must be 0 or 1" >&2; exit 2 ;; esac
case "${ELIXIR_OFFLINE:-0}" in 0|1) ;; *) echo "in-elixir: ELIXIR_OFFLINE must be 0 or 1" >&2; exit 2 ;; esac
case "${MIX_ENV:-dev}" in dev|test|prod) ;; *) echo "in-elixir: MIX_ENV must be dev, test or prod" >&2; exit 2 ;; esac
line="$(grep -E '^ELIXIR_IMAGE=' "$unit/image.lock" || true)"
[ "$(printf '%s\n' "$line" | grep -c .)" = 1 ] || { echo "in-elixir: ELIXIR_IMAGE must appear exactly once in image.lock" >&2; exit 2; }
image="${line#*=}"
[[ $image =~ ^[a-z0-9][a-z0-9./_:-]*@sha256:[0-9a-f]{64}$ ]] || { echo "in-elixir: ELIXIR_IMAGE is not digest-pinned" >&2; exit 2; }
home="${MIX_HOME_DIR:-$unit/.mix-home}"
mkdir -p "$home"
off=""; [ "${ELIXIR_OFFLINE:-0}" = 0 ] || off=1
if [ "${ELIXIR_NATIVE:-0}" = 1 ]; then
  cd "$unit"
  exec env -i PATH="${PATH:-/usr/bin:/bin}" HOME="$home" MIX_HOME="$home/mix" HEX_HOME="$home/hex" LANG="${LANG:-C.UTF-8}" \
    MIX_ENV="${MIX_ENV:-dev}" ${off:+HEX_OFFLINE=1} "$@"
fi
net=()
# the network is cut by the CONTAINER, not by a Mix flag: a call the caller declared offline gets --network none whatever Mix is given
if [ -n "$off" ]; then net=(--network none); fi
case "${IN_ELIXIR_NAME:-x}" in *[!A-Za-z0-9_.-]*) echo "in-elixir: IN_ELIXIR_NAME has a character outside [A-Za-z0-9_.-]" >&2; exit 2 ;; esac
# shellcheck disable=SC2054
cmd=(docker run --rm ${IN_ELIXIR_NAME:+--name "$IN_ELIXIR_NAME"} --cpus 2 --memory 2g --pids-limit 512 --read-only --tmpfs /tmp:exec,size=512m
  --cap-drop ALL --security-opt no-new-privileges
  --user "${ELIXIR_USER:-$(id -u):$(id -g)}"
  -e HOME=/mixhome -e MIX_HOME=/mixhome/mix -e HEX_HOME=/mixhome/hex -e "MIX_ENV=${MIX_ENV:-dev}" ${off:+-e HEX_OFFLINE=1}
  -v "$unit:/work" -v "$home:/mixhome" -w /work ${net[@]+"${net[@]}"} "$image" "$@")
if [ -n "${IN_ELIXIR_DRY:-}" ]; then printf '%q ' "${cmd[@]}"; echo; exit 0; fi
exec "${cmd[@]}"
