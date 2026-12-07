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
[ "${GRADLE_OFFLINE:-0}" = 1 ] && net=(--network none)
# shellcheck disable=SC2054
cmd=(docker run --rm --cpus 2 --memory 2g --pids-limit 512 --read-only --tmpfs /tmp:exec,size=512m
  --cap-drop ALL --security-opt no-new-privileges
  --user "$(id -u):$(id -g)" -e HOME=/gradle-home -e GRADLE_USER_HOME=/gradle-home
  -v "$unit:/work" -v "$gh:/gradle-home" -w /work ${net[@]+"${net[@]}"} "$image" "$@")
if [ -n "${IN_JDK_DRY:-}" ]; then printf '%q ' "${cmd[@]}"; echo; exit 0; fi
exec "${cmd[@]}"
