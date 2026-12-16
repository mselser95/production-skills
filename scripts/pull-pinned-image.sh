#!/usr/bin/env bash
# pull-pinned-image.sh REF -- pull ONE digest-pinned image, mirror first, with bounded retry. REF is `repo[:tag]@sha256:<64 hex>`.
# For a Docker Hub image (no registry host in REF) the pull goes to mirror.gcr.io/<path>@<digest> FIRST, then to docker.io. The digest
# is the binding: the daemon verifies it on either source, so the mirror cannot substitute content. A non-Hub image (quay.io, gcr.io,
# ...) is not on the Hub mirror and goes straight to its own registry. Each source gets at most 3 attempts; only a TRANSIENT failure
# (resolve failure, i/o timeout, dial/connection reset or refused, TLS handshake timeout, HTTP 5xx/408/429, EOF) is retried, backoff
# 3 s then 6 s, so one source waits at most 9 s and the whole call at most 18 s (< 30 s). Anything else (manifest unknown, digest
# mismatch, unauthorized, denied, not found) is permanent: it is never retried, a permanent MIRROR failure falls through to docker.io
# at once, a permanent failure on the LAST source fails the call at once. Every attempt and its class is printed.
# After a mirror success the image is also tagged `repo:tag` (best effort) so a tag@digest reference resolves locally.
# Env: PULL_PINNED_MIRROR (default mirror.gcr.io; empty = no mirror), PULL_PINNED_SLEEP (backoff command, default `sleep`).
# Exit: 0 pulled - 1 every source failed - 2 usage / REF is not digest-pinned.
set -uo pipefail

ref="${1:-}"
mirror="${PULL_PINNED_MIRROR-mirror.gcr.io}"
nap="${PULL_PINNED_SLEEP:-sleep}"
if [[ ! "$ref" =~ ^([^@]+)@(sha256:[0-9a-f]{64})$ ]]; then echo "pull-pinned-image: usage: $0 repo[:tag]@sha256:<64 hex>" >&2; exit 2; fi
name="${BASH_REMATCH[1]}"; digest="${BASH_REMATCH[2]}"
tag=""; repo="$name"
last="${name##*/}"; if [[ "$last" == *:* ]]; then tag="${last#*:}"; repo="${name%:*}"; fi

# Docker Hub iff the first path segment is not a registry host (no dot, no colon, not localhost) or the host is docker.io.
hub_path=""
first="${repo%%/*}"
case "$repo" in
  docker.io/*|index.docker.io/*|registry-1.docker.io/*) hub_path="${repo#*/}" ;;
  */*) if [[ "$first" != *.* && "$first" != *:* && "$first" != localhost ]]; then hub_path="$repo"; fi ;;
  *) hub_path="library/$repo" ;;
esac
if [ -n "$hub_path" ] && [[ "$hub_path" != */* ]]; then hub_path="library/$hub_path"; fi

sources=()
if [ -n "$hub_path" ] && [ -n "$mirror" ]; then sources+=("$mirror/$hub_path@$digest"); fi
sources+=("$name@$digest")

# classify TEXT -> "transient" | "permanent". Permanent wins: "manifest unknown" is never retried.
classify() {
  if grep -Eiq 'digest.*(mismatch|did not match)|manifest unknown|unauthorized|denied|not found|no such' <<<"$1"; then echo permanent
  elif grep -Eiq 'failed to resolve reference|error from registry|i/o timeout|timed out|timeout|dial tcp|connection (reset|refused)|TLS handshake|unexpected EOF|(^|[^a-z])EOF|(status|error|code|HTTP)[^0-9]{0,12}(5[0-9][0-9]|408|429)|too many requests|temporarily unavailable' <<<"$1"; then echo transient
  else echo permanent; fi
}

n=${#sources[@]}; si=0
for src in "${sources[@]}"; do
  si=$((si + 1)); attempt=1; delay=3
  while :; do
    err=$(docker pull --quiet "$src" 2>&1 >/dev/null); rc=$?
    if [ "$rc" = 0 ]; then
      echo "pull-pinned-image: $src attempt $attempt/3: ok"
      if [ "$src" != "$name@$digest" ] && [ -n "$tag" ]; then docker tag "$src" "$repo:$tag" >/dev/null 2>&1 || true; fi
      exit 0
    fi
    class=$(classify "$err")
    echo "pull-pinned-image: $src attempt $attempt/3: failed ($class): $(printf '%s' "$err" | tr '\n' ' ' | cut -c1-200)" >&2
    if [ "$class" != transient ]; then
      if [ "$si" -lt "$n" ]; then echo "pull-pinned-image: $src: permanent, falling back to the next source" >&2; break; fi
      echo "pull-pinned-image: $src: permanent failure, not retried" >&2; exit 1
    fi
    if [ "$attempt" -ge 3 ]; then
      if [ "$si" -lt "$n" ]; then echo "pull-pinned-image: $src: still failing after 3 attempts, falling back" >&2; break; fi
      echo "pull-pinned-image: $src: still failing after 3 attempts (transient), giving up" >&2; exit 1
    fi
    echo "pull-pinned-image: $src: transient failure, retrying in ${delay}s" >&2
    "$nap" "$delay"; attempt=$((attempt + 1)); delay=$((delay * 2))
  done
done
exit 1
