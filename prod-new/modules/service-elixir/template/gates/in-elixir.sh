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
#   IN_ELIXIR_NAME=N  name the container (for humans only: the exit trap, also on INT and TERM, `docker rm -f`s the container BY ID read from
#                     --cidfile, only if this run created it; a name may be another container's and `timeout` kills only the docker CLIENT)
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
# The container this run creates is removed on EVERY exit (also INT, TERM, a caller's `timeout`): BY ID, read from --cidfile, never by name. The
# cidfile is in its own private directory that no container mounts (code in a container could otherwise write another container's id there),
# and its content must be exactly one line of 64 lowercase hex digits; anything else (none created, garbage, two lines) removes nothing.
cidd=""   # the traps below are armed BEFORE the directory exists: a TERM (a caller's `timeout`) landing between mktemp and the trap left it behind
# shellcheck disable=SC2317  # run from the EXIT trap
cleanup_cid() {
  trap '' TERM INT   # a second signal (`timeout` signals the child AND its group: two TERMs back to back) must not abort the removal half-way
  local id=""
  [ -n "$cidd" ] || return 0
  if [ -s "$cidd/cid" ]; then id="$(cat "$cidd/cid" 2>/dev/null)" || id=""; fi
  if [[ $id =~ ^[0-9a-f]{64}$ ]]; then if docker rm -f "$id" >/dev/null 2>&1; then :; fi; fi
  rm -rf "$cidd" 2>/dev/null || echo "in-elixir: could not remove $cidd" >&2
}
trap cleanup_cid EXIT
trap 'exit 130' INT TERM
cidd="$(mktemp -d "${TMPDIR:-/tmp}/in-elixir-cid.XXXXXX")"
cidc="$(cd "$cidd" && pwd -P)/"   # canonical: a symlinked or relative TMPDIR cannot slip past the comparison
case "$cidc" in "$(cd "$unit" && pwd -P)"/*|"$(cd "$home" && pwd -P)"/*) echo "in-elixir: TMPDIR is inside a mounted directory: refusing" >&2; rm -rf "$cidd"; exit 2 ;; esac
# shellcheck disable=SC2054
cmd=(docker run --rm --cidfile "$cidd/cid" ${IN_ELIXIR_NAME:+--name "$IN_ELIXIR_NAME"} --cpus 2 --memory 2g --pids-limit 512 --read-only --tmpfs /tmp:exec,size=512m
  --cap-drop ALL --security-opt no-new-privileges
  --user "${ELIXIR_USER:-$(id -u):$(id -g)}"
  -e HOME=/mixhome -e MIX_HOME=/mixhome/mix -e HEX_HOME=/mixhome/hex -e "MIX_ENV=${MIX_ENV:-dev}" ${off:+-e HEX_OFFLINE=1}
  -v "$unit:/work" -v "$home:/mixhome" -w /work ${net[@]+"${net[@]}"} "$image" "$@")
if [ -n "${IN_ELIXIR_DRY:-}" ]; then printf '%q ' "${cmd[@]}"; echo; exit 0; fi
# The docker client runs in the BACKGROUND (stdin kept) and the wrapper `wait`s: bash defers a trap until its foreground child exits, so a TERM or
# INT from the caller (`timeout`, a CI cancel) would otherwise be held until the container ended. The signal is forwarded to the client, the wait
# is bounded (1.5 s: a container that ignores TERM cannot hang the wrapper), then `exit` runs the EXIT trap, which removes the container by id.
# shellcheck disable=SC2317  # run from the INT and TERM traps
# bash starts a background job with INT ignored, so an INT would never reach the client: INT is passed on as TERM (trap 'fwd TERM 130' INT)
fwd() { # SIGNAL EXIT-CODE
  trap 'exit "$2"' TERM INT   # a second signal exits at once (still through the EXIT trap)
  if kill -"$1" "$child" 2>/dev/null; then :; fi
  # a JVM or a BEAM node will normally not stop within 1.5 s: the container is then force-removed by id from the EXIT trap, as intended
  for _ in 1 2 3; do if ! kill -0 "$child" 2>/dev/null; then break; fi; /bin/sleep 0.5; done
  exit "$2"
}
"${cmd[@]}" <&0 &
child=$!
trap 'fwd TERM 143' TERM
trap 'fwd TERM 130' INT
rc=0; wait "$child" || rc=$?
exit "$rc"
