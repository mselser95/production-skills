#!/usr/bin/env bash
# in-dotnet.sh CMD...: run CMD inside the SDK image pinned by digest in image.lock (parsed, never sourced),
# as the invoking user, with resource limits and a package cache under .cache/. DOTNET_NATIVE=1 skips docker
# (CI inside the SDK image). DOTNET_NETWORK=none runs offline (the cache must already hold the packages).
# IN_DOTNET_DRY=1 validates and prints the docker command without running it.
set -euo pipefail
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
native="${DOTNET_NATIVE:-0}"
case "$native" in 0|1) ;; *) echo "in-dotnet: DOTNET_NATIVE must be 0 or 1" >&2; exit 2 ;; esac
net="${DOTNET_NETWORK:-bridge}"
case "$net" in bridge|none) ;; *) echo "in-dotnet: DOTNET_NETWORK must be bridge or none" >&2; exit 2 ;; esac
image="$(sed -n 's/^SDK_IMAGE=\(.*\)$/\1/p' "$unit/image.lock")"
if ! printf '%s' "$image" | grep -Eq '^[a-z0-9][a-z0-9./_:-]*@sha256:[0-9a-f]{64}$'; then
  echo "in-dotnet: SDK_IMAGE in image.lock is not pinned by sha256 digest" >&2; exit 2
fi
if [ "$native" = 1 ]; then
  export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 DOTNET_SKIP_FIRST_TIME_EXPERIENCE=1
  cd "$unit" && exec "$@"
fi
mkdir -p "$unit/.cache/nuget"
cmd=(docker run --rm --init --cpus 2 --memory 3g --pids-limit 1024 --network "$net"
  --user "$(id -u):$(id -g)" --cap-drop ALL --security-opt no-new-privileges
  -e HOME=/work/.cache/home -e DOTNET_CLI_HOME=/work/.cache/home -e NUGET_PACKAGES=/work/.cache/nuget
  -e DOTNET_CLI_TELEMETRY_OPTOUT=1 -e DOTNET_NOLOGO=1 -e DOTNET_SKIP_FIRST_TIME_EXPERIENCE=1
  -v "$unit:/work" -w /work "$image" "$@")
if [ "${IN_DOTNET_DRY:-}" = 1 ]; then printf '%s\n' "${cmd[*]}"; exit 0; fi
exec "${cmd[@]}"
