#!/usr/bin/env bash
# in-flutter.sh CMD...        run CMD inside the Flutter toolchain image of this unit, on a COPY of the sources.
# in-flutter.sh --build-image build that image from image.lock (the one step of the image's life with network).
#
# The image is not pulled: there is no upstream-official one (see image.lock). It is built from Google's release archive (sha256-verified by
# `docker build`) on a base image pinned by digest, and tagged with the Flutter version and the first 12 digits of the archive hash. Before
# every run the image's label must carry the archive hash that image.lock names, or the wrapper refuses to run.
#
# Run model: the unit is mounted READ-ONLY at /src; a separate writable directory ($IN_FLUTTER_WORK, default .cache/work, gitignored) is
# mounted at /work and holds the working copy (/work/app, recreated on every run), the pub cache and the home directory. A step can
# therefore never change a source file, this wrapper, the lock files or the image pin. Network: none by default; only `pub get` (and the
# dependency audit, a separate script) asks for IN_FLUTTER_NETWORK=bridge. Analytics are off (FLUTTER_SUPPRESS_ANALYTICS, CI).
#   IN_FLUTTER_NETWORK=none|bridge   (default none)
#   IN_FLUTTER_NAME=NAME             a name for the container (a name only labels it; the wrapper never removes by name)
#   IN_FLUTTER_CPUS / IN_FLUTTER_MEMORY   (default 2 / 6g)
#   IN_FLUTTER_WORK=DIR              the writable directory; must be under <unit>/.cache/ (anything else is refused, exit 2)
#   IN_FLUTTER_USER=UID:GID          the user inside the container (default: the caller's)
#   IN_FLUTTER_DRY=1                 validate and print the docker command, run nothing
# Exit status is the command's. A signal reaches the container through the docker client; the container THIS run created is removed by the id
# the runtime wrote to --cidfile, after the 64-hex check, and never by name.
set -euo pipefail
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
lock="$unit/image.lock"
key() { sed -n "s/^$1=\\(.*\\)\$/\\1/p" "$lock" | head -n 1; }
base="$(key BASE_IMAGE)"
version="$(key FLUTTER_VERSION)"
sha="$(key FLUTTER_ARCHIVE_SHA256)"
snapshot="$(key DEBIAN_SNAPSHOT)"
inrelease="$(key DEBIAN_INRELEASE_SHA256)"
precache="$(key PRECACHE_TREE_SHA256)"
if ! printf '%s' "$base" | grep -Eq '^[a-z0-9][a-z0-9./_:-]*@sha256:[0-9a-f]{64}$'; then
  echo "in-flutter: BASE_IMAGE in image.lock is not pinned by sha256 digest" >&2; exit 2
fi
printf '%s' "$inrelease" | grep -Eq '^[0-9a-f]{64}$' || { echo "in-flutter: DEBIAN_INRELEASE_SHA256 in image.lock is malformed" >&2; exit 2; }
printf '%s' "$precache" | grep -Eq '^[0-9a-f]{64}$' || { echo "in-flutter: PRECACHE_TREE_SHA256 in image.lock is malformed" >&2; exit 2; }
printf '%s' "$snapshot" | grep -Eq '^[0-9]{8}T[0-9]{6}Z$' || { echo "in-flutter: DEBIAN_SNAPSHOT in image.lock is malformed" >&2; exit 2; }
if ! printf '%s' "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || ! printf '%s' "$sha" | grep -Eq '^[0-9a-f]{64}$'; then
  echo "in-flutter: FLUTTER_VERSION or FLUTTER_ARCHIVE_SHA256 in image.lock is malformed" >&2; exit 2
fi
tag="mobile-flutter-sdk:${version}-${sha:0:12}"
net="${IN_FLUTTER_NETWORK:-none}"
case "$net" in bridge|none) ;; *) echo "in-flutter: IN_FLUTTER_NETWORK must be bridge or none" >&2; exit 2 ;; esac
cpus="${IN_FLUTTER_CPUS:-2}"; mem="${IN_FLUTTER_MEMORY:-6g}"
printf '%s' "$cpus" | grep -Eq '^[0-9]+$' || { echo "in-flutter: IN_FLUTTER_CPUS must be an integer" >&2; exit 2; }
printf '%s' "$mem" | grep -Eq '^[0-9]+[gm]$' || { echo "in-flutter: IN_FLUTTER_MEMORY must look like 6g" >&2; exit 2; }
name="${IN_FLUTTER_NAME:-}"
if [ -n "$name" ] && ! printf '%s' "$name" | grep -Eq '^[a-z0-9][a-z0-9_.-]{0,62}$'; then
  echo "in-flutter: IN_FLUTTER_NAME is not a plain container name" >&2; exit 2
fi
user="${IN_FLUTTER_USER:-$(id -u):$(id -g)}"
printf '%s' "$user" | grep -Eq '^[0-9]+:[0-9]+$' || { echo "in-flutter: IN_FLUTTER_USER must be UID:GID" >&2; exit 2; }
platform="linux/amd64" # Google ships the Linux SDK for x86-64 only; on an arm64 host the image runs emulated (slower, same results)

if [ "${1:-}" = "--print-tag" ]; then printf '%s\n' "$tag"; exit 0; fi
if [ "${1:-}" = "--build-image" ]; then
  [ "$#" = 1 ] || { echo "in-flutter: --build-image takes no further argument" >&2; exit 2; }
  cmd=(docker build --platform "$platform" --memory "$mem" -t "$tag"
    --build-arg "BASE_IMAGE=$base" --build-arg "FLUTTER_VERSION=$version" --build-arg "FLUTTER_ARCHIVE_SHA256=$sha" --build-arg "DEBIAN_SNAPSHOT=$snapshot" --build-arg "DEBIAN_INRELEASE_SHA256=$inrelease" --build-arg "PRECACHE_TREE_SHA256=$precache" "$unit/image")
  if [ "${IN_FLUTTER_DRY:-}" = 1 ]; then printf '%s\n' "${cmd[*]}"; exit 0; fi
  exec "${cmd[@]}"
fi
[ "$#" -ge 1 ] || { echo "usage: in-flutter.sh CMD... | --build-image" >&2; exit 2; }

if [ "${IN_FLUTTER_DRY:-}" != 1 ]; then
  have="$(docker image inspect --format '{{index .Config.Labels "dev.flutter.archive.sha256"}}' "$tag" 2>/dev/null || true)"
  if [ "$have" != "$sha" ]; then
    echo "in-flutter: image $tag is missing or does not carry the archive hash of image.lock; run: gates/in-flutter.sh --build-image" >&2; exit 2
  fi
fi

# The writable directory is the unit's own build path and nothing else: a directory the wrapper creates under <unit>/.cache/. Anything else
# (the home directory, /, the unit itself, a path with `..` or a .git component) is refused BEFORE it is created or mounted read-write.
work="${IN_FLUTTER_WORK:-$unit/.cache/work}"
case "$work" in
  "$unit"/.cache/*) ;;
  *) echo "in-flutter: IN_FLUTTER_WORK must be a directory under $unit/.cache/ (got a path outside the unit's build path)" >&2; exit 2 ;;
esac
case "$work/" in */../*|*/./*|*//*|*/.git/*) echo "in-flutter: IN_FLUTTER_WORK must not contain '..', '.', an empty or a .git component" >&2; exit 2 ;; esac
case "$work" in */.cache/) echo "in-flutter: IN_FLUTTER_WORK names the cache root itself" >&2; exit 2 ;; esac
mkdir -p "$work"
work="$(cd "$work" && pwd -P)"
case "$work" in "$(cd "$unit" && pwd -P)"/.cache/*) ;; *) echo "in-flutter: IN_FLUTTER_WORK resolves outside the unit's build path (a symlink?)" >&2; exit 2 ;; esac

cidd="$(mktemp -d "${TMPDIR:-/tmp}/in-flutter-cid.XXXXXX")"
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
# The client runs as a BACKGROUND job that this script waits for: a trap cannot run while a foreground child does. A signal is passed to the
# client as TERM (it proxies it to the container); if the container ignores it, after 10 s this script exits and the EXIT trap removes it by id.
child=""
run_bg() { "$@" <&0 & child=$!; local r=0; wait "$child" || r=$?; child=""; return "$r"; }
on_signal() {
  # shellcheck disable=SC2064  # expanded NOW on purpose: the first signal's exit code
  trap "exit $1" TERM INT   # a second signal exits at once (still through the EXIT trap), with the first signal's code: 143 after TERM, 130 after INT
  if [ -n "$child" ]; then
    kill -s TERM "$child" 2>/dev/null || true
    for _ in $(seq 1 50); do kill -0 "$child" 2>/dev/null || break; /bin/sleep 0.2; done
  fi
  exit "$1"
}
trap 'on_signal 143' TERM
trap 'on_signal 130' INT
case "$(cd "$cidd" && pwd -P)/" in
  "$(cd "$unit" && pwd -P)"/*|"$work"/*) echo "in-flutter: TMPDIR is inside a mounted path; the cidfile would be writable from the container" >&2; exit 2 ;;
esac

# The prelude runs inside the container: a fresh working copy of the sources (no .cache, no build output), then the command.
prelude='set -euo pipefail
rm -rf /work/app && mkdir -p /work/app /work/pub-cache /work/home /work/tmp
( cd /src && tar -c --exclude=./.cache --exclude=./.dart_tool --exclude=./build . ) | tar -x -C /work/app
cd /work/app
exec "$@"'
args=(docker run --rm --init --cidfile "$cidd/cid" --platform "$platform" --cpus "$cpus" --memory "$mem" --pids-limit 1024
  --network "$net" --user "$user" --cap-drop ALL --security-opt no-new-privileges
  -e HOME=/work/home -e PUB_CACHE=/work/pub-cache -e TMPDIR=/work/tmp
  -e FLUTTER_SUPPRESS_ANALYTICS=true -e CI=true -e DART_SUPPRESS_ANALYTICS=true -e NO_COLOR=1
  -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e GIT_CONFIG_VALUE_0=/opt/flutter
  -v "$unit:/src:ro" -v "$work:/work" -w /work)
[ -z "$name" ] || args+=(--name "$name")
args+=("$tag" bash -c "$prelude" in-flutter "$@")
if [ "${IN_FLUTTER_DRY:-}" = 1 ]; then printf '%s\n' "${args[*]}"; exit 0; fi
rc=0
run_bg "${args[@]}" || rc=$?
exit "$rc"
