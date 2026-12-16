#!/usr/bin/env bash
# audit.sh --lockfile=/src/FILE...: the dependency audit, osv-scanner (image pinned by digest in image.lock, read as DATA, never sourced)
# over the lock files named as arguments; the unit is mounted READ-ONLY at /src. The scanner needs the NETWORK (it asks osv.dev for the
# advisories of every locked component) and fails closed: a finding, a scanner error or a timeout is a non-zero exit, and the recipe's
# own status decides the gate. Nothing is cached between runs and the scanner gets no capabilities.
#   AUDIT_TIMEOUT   seconds, default 120 (an inner `timeout` around the docker client)
# The container this run creates is removed on EVERY exit (also INT, TERM, the timeout): BY ID read from --cidfile, never by name (a name may
# be another container's, and `timeout` kills only the docker CLIENT). The cidfile is in its own private directory that no container mounts
# (code in a container could otherwise write another container's id there), and its content must be exactly one line of 64 lowercase hex
# digits; anything else (none created, garbage, two lines) removes nothing.
set -euo pipefail
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[ "$#" -ge 1 ] || { echo "audit: no --lockfile=/src/FILE argument" >&2; exit 2; }
for a in "$@"; do
  [[ $a =~ ^--lockfile=/src/[A-Za-z0-9._][A-Za-z0-9._/-]*$ ]] && [[ $a != *..* ]] || { echo "audit: argument '$a' is not --lockfile=/src/FILE" >&2; exit 2; }
done
case "${AUDIT_TIMEOUT:-120}" in ''|*[!0-9]*) echo "audit: AUDIT_TIMEOUT must be whole seconds" >&2; exit 2 ;; esac
line="$(grep -E '^OSV_IMAGE=' "$unit/image.lock" || true)"
[ "$(printf '%s\n' "$line" | grep -c .)" = 1 ] || { echo "audit: OSV_IMAGE must appear exactly once in image.lock" >&2; exit 2; }
image="${line#*=}"
[[ $image =~ ^[a-z0-9][a-z0-9./_:-]*@sha256:[0-9a-f]{64}$ ]] || { echo "audit: OSV_IMAGE is not digest-pinned" >&2; exit 2; }
cidd=""   # the traps below are armed BEFORE the directory exists: a TERM (a caller's `timeout`) landing between mktemp and the trap left it behind
# shellcheck disable=SC2317  # run from the EXIT trap
cleanup_cid() {
  trap '' TERM INT   # a second signal (`timeout` signals the child AND its group: two TERMs back to back) must not abort the removal half-way
  local id=""
  [ -n "$cidd" ] || return 0
  if [ -s "$cidd/cid" ]; then id="$(cat "$cidd/cid" 2>/dev/null)" || id=""; fi
  if [[ $id =~ ^[0-9a-f]{64}$ ]]; then if docker rm -f "$id" >/dev/null 2>&1; then :; fi; fi
  rm -rf "$cidd" 2>/dev/null || echo "audit: could not remove $cidd" >&2
}
trap cleanup_cid EXIT
trap 'exit 130' INT TERM
cidd="$(mktemp -d "${TMPDIR:-/tmp}/audit-cid.XXXXXX")"
cidc="$(cd "$cidd" && pwd -P)/"   # canonical: a symlinked or relative TMPDIR cannot slip past the comparison
case "$cidc" in "$(cd "$unit" && pwd -P)"/*) echo "audit: TMPDIR is inside a mounted directory: refusing" >&2; rm -rf "$cidd"; exit 2 ;; esac
cmd=(timeout "${AUDIT_TIMEOUT:-120}" docker run --rm --cidfile "$cidd/cid" --cpus 1 --memory 1g --pids-limit 512
  --cap-drop ALL --security-opt no-new-privileges
  -v "$unit:/src:ro" "$image" scan source "$@")
# The docker client runs in the BACKGROUND (stdin kept) and the wrapper `wait`s: bash defers a trap until its foreground child exits, so a TERM or
# INT from the caller (`timeout`, a CI cancel) would otherwise be held until the container ended. The signal is forwarded to the client, the wait
# is bounded (1.5 s: a container that ignores TERM cannot hang the wrapper), then `exit` runs the EXIT trap, which removes the container by id.
# bash starts a background job with INT ignored, so an INT would never reach the client: INT is passed on as TERM (trap 'fwd TERM 130' INT)
# shellcheck disable=SC2317  # run from the INT and TERM traps
fwd() { # SIGNAL EXIT-CODE
  trap 'exit "$2"' TERM INT   # a second signal exits at once (still through the EXIT trap)
  if kill -"$1" "$child" 2>/dev/null; then :; fi
  # a scanner will normally not stop within 1.5 s: the container is then force-removed by id from the EXIT trap, as intended
  for _ in 1 2 3; do if ! kill -0 "$child" 2>/dev/null; then break; fi; /bin/sleep 0.5; done
  exit "$2"
}
"${cmd[@]}" <&0 &
child=$!
trap 'fwd TERM 143' TERM
trap 'fwd TERM 130' INT
rc=0; wait "$child" || rc=$?
exit "$rc"
