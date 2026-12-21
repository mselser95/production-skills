#!/usr/bin/env bash
# prepull-pinned-images.sh -- pre-pull the pinned prometheus/promtool images named by the module image.lock files, so a cold pull
# does not count against module-rules-test.sh's per-call timeout. Each pull is retried ONLY on a network-class failure (dial / i/o
# timeout, connection reset or refused, TLS handshake timeout, HTTP 5xx or 429): at most 4 attempts, backoff 5 s, 10 s, 20 s (35 s
# of waiting). Anything else (manifest unknown, digest mismatch, unauthorized, ...) fails on the first attempt: a digest mismatch is
# never retried away. Every attempt and its classification is printed.
# Env: PREPULL_ROOT (repo root, default: this script's repo), PREPULL_SLEEP (command used for the backoff, default `sleep`).
# Exit: 0 all pulled - 1 a pull failed or no pinned image in any lock.
set -uo pipefail

root="${PREPULL_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
nap="${PREPULL_SLEEP:-sleep}"
cd "$root" || exit 1

refs=$(for lock in prod-new/modules/*/*/image.lock prod-new/modules/*/*/observability/image.lock; do
  [ -f "$lock" ] || continue
  for k in prometheus promtool; do
    image=$(sed -n "s/^$k\.image = //p" "$lock") || exit 1; tag=$(sed -n "s/^$k\.tag = //p" "$lock") || exit 1; digest=$(sed -n "s/^$k\.digest = //p" "$lock") || exit 1
    if [ -n "$image" ] && [ -n "$tag" ] && [ -n "$digest" ]; then echo "$image:$tag@$digest"; fi
  done
done | sort -u; st=("${PIPESTATUS[@]}"); exit $((st[0] || st[1]))) || { echo "module-rules: sort aborted (rc $?): a partial image list is not a result" >&2; exit 1; }
if [ -z "$refs" ]; then echo "module-rules: no pinned prometheus image in any lock" >&2; exit 1; fi

# classify TEXT -> "network" | "permanent"
classify() {
  if grep -Eiq 'digest.*(mismatch|did not match)|manifest unknown|unauthorized|denied|not found' <<<"$1"; then echo permanent
  elif grep -Eiq 'i/o timeout|dial tcp|connection reset|connection refused|TLS handshake timeout|(status|error|code|HTTP)[^0-9]{0,12}(5[0-9][0-9]|429)|too many requests' <<<"$1"; then echo network
  else echo permanent; fi
}

for ref in $refs; do
  attempt=1; delay=5
  while :; do
    err=$(docker pull --quiet "$ref" 2>&1 >/dev/null); rc=$?
    if [ "$rc" = 0 ]; then echo "prepull: $ref attempt $attempt/4: ok"; break; fi
    class=$(classify "$err")
    echo "prepull: $ref attempt $attempt/4: failed ($class): $(printf '%s' "$err" | tr '\n' ' ' | cut -c1-200)" >&2
    if [ "$class" != network ]; then echo "prepull: $ref: permanent failure, not retried" >&2; exit 1; fi
    if [ "$attempt" -ge 4 ]; then echo "prepull: $ref: still failing after 4 attempts (network), giving up" >&2; exit 1; fi
    echo "prepull: $ref: network failure, retrying in ${delay}s" >&2
    "$nap" "$delay"; attempt=$((attempt + 1)); delay=$((delay * 2))
  done
done
