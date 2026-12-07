#!/usr/bin/env bash
# in-dotnet.sh CMD...: run CMD inside the SDK image pinned by digest in image.lock (parsed, never sourced),
# as the invoking user, with resource limits and a package cache under .cache/. DOTNET_NATIVE=1 skips docker
# (CI inside the SDK image). DOTNET_NETWORK=none runs offline (the cache must already hold the packages).
# Native mode runs with a CLEARED environment (an explicit allowlist of names); docker mode forwards no host
# environment at all, only the -e values below. IN_DOTNET_DRY=1 validates and prints the docker command without running it.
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
  # The environment IS MSBuild input (RunAnalyzers, NoWarn, CustomBeforeMicrosoftCommonProps, MSBUILD*, DOTNET_*,
  # Directory*): nothing is inherited except this allowlist; the rest is cleared.
  keep=()
  for n in PATH HOME TMPDIR LANG LC_ALL TERM CI GITHUB_ACTIONS NUGET_PACKAGES DOTNET_CLI_HOME; do
    [ -z "${!n+x}" ] || keep+=("$n=${!n}")
  done
  cd "$unit" && exec env -i "${keep[@]}" DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 DOTNET_SKIP_FIRST_TIME_EXPERIENCE=1 "$@"
fi
mkdir -p "$unit/.cache/nuget"
# The unit is mounted read-write (the build writes obj/ bin/ .cache/ next to the sources), so a test that runs in
# the container could rewrite the very files later lanes execute (this wrapper, the Makefile, the gate scripts, the
# props). Those paths are mounted READ-ONLY on top of the unit mount: a write fails with EROFS inside the container
# and the host copy cannot change during the run. Only paths that exist are mounted (docker would create the rest).
ro=()
for p in gates Makefile unit.mk Dockerfile .dockerignore image.lock global.json nuget.config Directory.Build.props \
  Directory.Build.targets Directory.Packages.props BannedSymbols.txt .editorconfig tests/.editorconfig .config .github \
  production.yaml Svc.slnx tests/Svc.Tests/stryker-core.json tests/Svc.Tests/stryker-orchestration.json \
  tests/Svc.Tests/Architecture/BoundaryTests.cs tests/Svc.Tests/Http/ObservabilityContractTests.cs tests/BannedSymbols.Tests.txt \
  tests/Svc.Tests/Support/UnitFiles.cs; do
  [ -e "$unit/$p" ] && ro+=(-v "$unit/$p:/work/$p:ro")
done
# IN_DOTNET_RO_BUILD=1 (the test lanes): src/ and the test project's obj/ and bin/ are read-only too, so a test cannot rewrite a core
# source or drop a *.props/*.targets under obj/ (MSBuild imports obj/<proj>.csproj.*.props by wildcard) for a later lane to import.
if [ "${IN_DOTNET_RO_BUILD:-0}" = 1 ]; then
  for p in src tests/Svc.Tests/obj tests/Svc.Tests/bin; do
    if [ -e "$unit/$p" ]; then ro+=(-v "$unit/$p:/work/$p:ro"); fi
  done
fi
cmd=(docker run --rm --init --cpus 2 --memory 3g --pids-limit 1024 --network "$net"
  --user "$(id -u):$(id -g)" --cap-drop ALL --security-opt no-new-privileges
  -e HOME=/work/.cache/home -e DOTNET_CLI_HOME=/work/.cache/home -e NUGET_PACKAGES=/work/.cache/nuget
  -e DOTNET_CLI_TELEMETRY_OPTOUT=1 -e DOTNET_NOLOGO=1 -e DOTNET_SKIP_FIRST_TIME_EXPERIENCE=1
  -v "$unit:/work" "${ro[@]}" -w /work "$image" "$@")
if [ "${IN_DOTNET_DRY:-}" = 1 ]; then printf '%s\n' "${cmd[*]}"; exit 0; fi
exec "${cmd[@]}"
