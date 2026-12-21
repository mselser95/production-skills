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
cfg="$(mktemp "${TMPDIR:-/tmp}/audit.XXXXXX")"; cidd="$(mktemp -d "${TMPDIR:-/tmp}/audit.XXXXXX")"; name="${IN_NODE_NAME:-in-node-$$}-audit"
# `timeout` kills only the docker client: remove the container THIS run created, by id from --cidfile (never by name: it may be someone else's)
cleanup() {
  if [ -s "$cidd/cid" ]; then
    local id
    id="$(cat "$cidd/cid" 2>/dev/null)" || id=""
    # a container id is exactly one line of 64 lowercase hex digits: anything else (garbage, two lines) removes nothing
    if [[ $id =~ ^[0-9a-f]{64}$ ]]; then docker rm -f "$id" >/dev/null 2>&1 || true; fi
  fi
  rm -rf "$cfg" "$cidd"
}
trap cleanup EXIT
# A signal reaches this script while the docker client runs: the client runs as a BACKGROUND job that this script `wait`s for, because a trap
# cannot run while a FOREGROUND child does (the signal would be held until the container finished, and lost to a KILL). The trap passes TERM
# to the client (bash starts background jobs with INT ignored, so INT is passed on as TERM), which proxies it to the container; if the
# container ignores it, after 10 s this script exits and the EXIT trap removes the container by id. A second signal exits at once. stdin stays
# the caller's (`<&0`: a background job would otherwise get /dev/null).
child=""
run_fg() { # <command...>: run it as a background job and wait for it
  "$@" <&0 &
  child=$!
  local r=0
  wait "$child" || r=$?
  child=""
  return "$r"
}
on_signal() { # <exit code>: pass TERM to the client, give it up to 10 s, then exit (the EXIT trap removes the container)
  # shellcheck disable=SC2064  # expanded NOW on purpose: the first signal's exit code
  trap "exit $1" TERM INT   # a second signal exits at once (still through the EXIT trap), with the first signal's code: 143 after TERM, 130 after INT
  if [ -n "$child" ]; then
    kill -s TERM "$child" 2>/dev/null || true
    for _ in $(seq 1 50); do kill -0 "$child" 2>/dev/null || break; sleep 0.2; done
  fi
  exit "$1"
}
trap 'on_signal 143' TERM
trap 'on_signal 130' INT
# the waiver file is validated (expiry, owner, duplicates) and rendered by gates/waivers.ts in Node
"$unit/gates/in-node.sh" node gates/waivers.ts gates/audit-waivers.txt >"$cfg"
rc=0
run_fg timeout "${AUDIT_TIMEOUT:-120}" docker run --rm --init --cpus 1 --memory 1g --pids-limit 800 \
  --cidfile "$cidd/cid" --name "$name" \
  -v "$unit/pnpm-lock.yaml":/src/pnpm-lock.yaml:ro -v "$cfg":/osv-scanner.toml:ro \
  "$OSV_IMAGE" scan source --config=/osv-scanner.toml --lockfile=/src/pnpm-lock.yaml || rc=$?
exit "$rc"
