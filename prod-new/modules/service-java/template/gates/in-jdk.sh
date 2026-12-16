#!/usr/bin/env bash
# in-jdk.sh CMD...: runs CMD in the pinned JDK image (image.lock JDK_IMAGE) with the unit mounted at /work.
# Non-root, read-only root filesystem, bounded cpu / memory / pids, a persistent Gradle home under
# .gradle-home/ (the dependency cache; checksums are verified against gradle/verification-metadata.xml).
# ENVIRONMENT IS CONFIGURATION for Gradle and the JVM (GRADLE_OPTS, JAVA_TOOL_OPTIONS, ORG_GRADLE_PROJECT_*,
# gradle.properties in the Gradle home): nothing of the caller's environment reaches the build. The docker
# path forwards exactly HOME and GRADLE_USER_HOME; the native path runs under `env -i` with the allowlist
# PATH HOME LANG JAVA_HOME GRADLE_USER_HOME. A Gradle home that holds a gradle.properties or an init script
# is refused (a poisoned cache is configuration too).
#   JAVA_NATIVE=1     skip docker (CI already inside a JDK 25 image)
#   IN_JDK_RO=1       read-only unit (every top-level entry mounted :ro under a tmpfs /work; build/ and .gradle/ writable) + throwaway Gradle home copy (docker path only)
#   GRADLE_OFFLINE=1  run with --network none: only the cached, locked dependencies can be used
#   IN_JDK_DRY=1      validate and print the docker command instead of running it
set -euo pipefail
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
case "${JAVA_NATIVE:-0}" in 0|1) ;; *) echo "in-jdk: JAVA_NATIVE must be 0 or 1" >&2; exit 2 ;; esac
case "${GRADLE_OFFLINE:-0}" in 0|1) ;; *) echo "in-jdk: GRADLE_OFFLINE must be 0 or 1" >&2; exit 2 ;; esac
line="$(grep -E '^JDK_IMAGE=' "$unit/image.lock" || true)"
[ "$(printf '%s\n' "$line" | grep -c .)" = 1 ] || { echo "in-jdk: JDK_IMAGE must appear exactly once in image.lock" >&2; exit 2; }
image="${line#*=}"
[[ $image =~ ^[a-z0-9][a-z0-9./_:-]*@sha256:[0-9a-f]{64}$ ]] || { echo "in-jdk: JDK_IMAGE is not digest-pinned" >&2; exit 2; }
gh="${GRADLE_HOME_DIR:-$unit/.gradle-home}"
mkdir -p "$gh"
if [ -n "$(find "$gh" -maxdepth 1 \( -name 'gradle.properties' -o -name 'init.gradle*' -o -name 'init.d' \) -print -quit)" ]; then
  echo "in-jdk: the Gradle home holds gradle.properties or an init script: refusing (configuration in the cache)" >&2; exit 2
fi
if [ "${JAVA_NATIVE:-0}" = 1 ]; then
  cd "$unit"
  exec env -i PATH="${PATH:-/usr/bin:/bin}" HOME="${HOME:-/tmp}" LANG="${LANG:-C.UTF-8}" \
    ${JAVA_HOME:+JAVA_HOME="$JAVA_HOME"} GRADLE_USER_HOME="$gh" "$@"
fi
net=()
# the network is cut by the CONTAINER, not by a Gradle flag: every call that may run contributor code (IN_JDK_RO=1) or that the caller
# declared offline (GRADLE_OFFLINE=1) gets --network none, whatever arguments Gradle is given
if [ "${GRADLE_OFFLINE:-0}" = 1 ] || [ "${IN_JDK_RO:-0}" = 1 ]; then net=(--network none); fi
# IN_JDK_RO=1 (the invocations that run contributor test code): the unit is mounted READ-ONLY under /work, with only build/
# and .gradle/ writable, and the Gradle home is a THROWAWAY copy (the cached distribution, compiled build scripts and
# init scripts a test could poison are never the real ones); the copy is discarded when the run ends.
mounts=(-v "$unit:/work" -v "$gh:/gradle-home")
ghrun=""
# The container this run creates is removed on EVERY exit (also INT, TERM, a caller's `timeout`): BY ID, read from --cidfile, never by name
# (a name may be another container's, and `timeout` kills only the docker CLIENT, the container would keep running). The cidfile is in its
# own private directory that no container mounts (code in a container could otherwise write another container's id there), and its
# content must be exactly one line of 64 lowercase hex digits; anything else (none created, garbage, two lines) removes nothing.
cidd="$(mktemp -d "${TMPDIR:-/tmp}/in-jdk-cid.XXXXXX")"
cidc="$(cd "$cidd" && pwd -P)/"   # canonical: a symlinked or relative TMPDIR cannot slip past the comparison
case "$cidc" in "$(cd "$unit" && pwd -P)"/*|"$(cd "$gh" && pwd -P)"/*) echo "in-jdk: TMPDIR is inside a mounted directory: refusing" >&2; rm -rf "$cidd"; exit 2 ;; esac
# shellcheck disable=SC2317  # run from the EXIT trap
cleanup_cid() {
  trap '' TERM INT   # a second signal (`timeout` signals the child AND its group: two TERMs back to back) must not abort the removal half-way
  local id=""
  if [ -s "$cidd/cid" ]; then id="$(cat "$cidd/cid" 2>/dev/null)" || id=""; fi
  if [[ $id =~ ^[0-9a-f]{64}$ ]]; then if docker rm -f "$id" >/dev/null 2>&1; then :; fi; fi
  rm -rf "$cidd" 2>/dev/null || echo "in-jdk: could not remove $cidd" >&2
}
# the throwaway home is removed on EVERY exit (a failing run, Ctrl-C, the dry run): chmod first, a read-only bit must not keep it.
# Under set -e a failing command inside an EXIT trap REPLACES the script's exit code, so no command here may fail: chmod is
# guarded, rm is retried once after 3 s (a bind mount can be released late) and a final failure is a stderr line, never an exit code.
trap 'cleanup_cid; [ -z "$ghrun" ] || { chmod -R u+w "$ghrun" 2>/dev/null || true; rm -rf "$ghrun" 2>/dev/null || { /bin/sleep 3; rm -rf "$ghrun" 2>/dev/null || echo "in-jdk: could not remove $ghrun" >&2; }; }' EXIT
trap 'exit 130' INT TERM
if [ "${IN_JDK_RO:-0}" = 1 ]; then
  mkdir -p "$unit/build" "$unit/.gradle"
  ghrun="$(mktemp -d "${TMPDIR:-/tmp}/in-jdk-home.XXXXXX")"
  # the CODE of the Gradle home is not copied but mounted READ-ONLY from the real home: the unpacked wrapper distribution and the
  # dependency cache (consumed as GRADLE_RO_DEP_CACHE, so Gradle needs no lock file in it). What is copied (daemon state, native
  # libraries, compiled build scripts) is the writable set, and it is thrown away.
  rodist=""; [ ! -d "$gh/wrapper/dists" ] || rodist="$(find "$gh/wrapper/dists" -mindepth 3 -maxdepth 3 -type d -name 'gradle-[0-9]*' -print -quit)"
  ( cd "$gh" && tar -c --exclude=./caches/modules-2 --exclude=./wrapper/dists . ) | ( cd "$ghrun" && tar -x )
  rom=(-e GRADLE_RO_DEP_CACHE=/ro-dep -v "$gh/caches/modules-2:/ro-dep/modules-2:ro")
  if [ -n "$rodist" ]; then
    rel="${rodist#"$gh"/}"; mkdir -p "$ghrun/$(dirname "$rel")"
    for z in "$(dirname "$rodist")"/*.ok "$(dirname "$rodist")"/*.lck; do if [ -e "$z" ]; then cp "$z" "$ghrun/$(dirname "$rel")/"; fi; done
    rom+=(-v "$rodist:/gradle-home/$rel:ro")
  fi
  # Gradle refuses a project directory it cannot write, so /work itself is an empty tmpfs (vanishes with the container) and
  # every top-level entry of the unit is mounted READ-ONLY inside it: an existing or new file under src/ cannot be written.
  mounts=(--tmpfs "/work:exec,mode=0777,size=64m")
  while IFS= read -r e; do
    case "$e" in build|.gradle|.gradle-home|.jqwik-database) continue ;; esac
    mounts+=(-v "$unit/$e:/work/$e:ro")
  done < <(find "$unit" -mindepth 1 -maxdepth 1 -exec basename {} \; | sort)
  mounts+=(-v "$unit/build:/work/build" -v "$unit/.gradle:/work/.gradle" -v "$ghrun:/gradle-home" "${rom[@]}")
  # build/ is writable for Gradle's bookkeeping and the reports, but what the test JVM EXECUTES is not: compiled main and test
  # classes, resources, generated sources and jars are mounted READ-ONLY over it (a test or main code that rewrites a
  # class file fails with EROFS). Writable: build/test-results, build/reports, build/tmp, build/jqwik and the rest of build/.
  for sub in classes resources generated libs; do
    mkdir -p "$unit/build/$sub"
    mounts+=(-v "$unit/build/$sub:/work/build/$sub:ro")
  done
fi
# shellcheck disable=SC2054
cmd=(docker run --rm --cpus 2 --memory 2g --pids-limit 512 --read-only --tmpfs /tmp:exec,size=512m
  --cidfile "$cidd/cid" --cap-drop ALL --security-opt no-new-privileges
  --user "$(id -u):$(id -g)" -e HOME=/gradle-home -e GRADLE_USER_HOME=/gradle-home
  "${mounts[@]}" -w /work ${net[@]+"${net[@]}"} "$image" "$@")
if [ -n "${IN_JDK_DRY:-}" ]; then printf '%q ' "${cmd[@]}"; echo; exit 0; fi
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
