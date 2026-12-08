#!/usr/bin/env bash
# The dependency audit: osv-scanner (image pinned by digest in image.lock) over pnpm-lock.yaml.
# Needs network (osv.dev) and fails closed: a finding, a scanner error or no lockfile is a failure.
# Accepted findings are listed in gates/audit-waivers.txt (id, expiry, owner, reason), validated by
# gates/waivers.ts and handed to osv-scanner as an explicit ignore config, never silently.
set -euo pipefail
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=gates/image-lock.sh
. "$unit/gates/image-lock.sh"
OSV_IMAGE="$(image_ref "$unit" OSV_IMAGE)"
[ -s "$unit/pnpm-lock.yaml" ] || { echo "audit: no pnpm-lock.yaml" >&2; exit 1; }
cfg="$(mktemp)"; name="${IN_NODE_NAME:-in-node-$$}-audit"
# `timeout` kills only the docker client: the container is named and removed by the trap, also on INT/TERM
trap 'rm -f "$cfg"; docker rm -f "$name" >/dev/null 2>&1 || true' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
# the waiver file is validated (expiry, owner, duplicates) and rendered by gates/waivers.ts in Node
"$unit/gates/in-node.sh" node gates/waivers.ts gates/audit-waivers.txt >"$cfg"
rc=0
timeout "${AUDIT_TIMEOUT:-120}" docker run --rm --init --cpus 1 --memory 1g --pids-limit 800 \
  --name "$name" \
  -v "$unit/pnpm-lock.yaml":/src/pnpm-lock.yaml:ro -v "$cfg":/osv-scanner.toml:ro \
  "$OSV_IMAGE" scan source --config=/osv-scanner.toml --lockfile=/src/pnpm-lock.yaml || rc=$?
exit "$rc"
