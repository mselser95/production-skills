#!/usr/bin/env bash
# Run a command inside the pinned Node image (image.lock NODE_IMAGE). The unit is mounted READ-ONLY at /src
# and copied (without node_modules) to /tmp/app in the container, where the command runs; nothing is cached
# between runs: every gate step starts from an empty container and installs from the lockfile.
# pnpm is installed at the version package.json pins (validated, see below).
# Limits: 1 cpu, 1 GiB, 800 pids, non-root, PID 1 is an init, hard timeout.
#   IN_NODE_NAME      container name (default in-node-<pid>; for humans only). The exit trap (also INT/TERM) `docker rm -f`s the container BY ID
#                     from --cidfile, only if this run created it (`timeout` kills only the docker CLIENT; a name may be someone else's).
#   IN_NODE_TIMEOUT   seconds, default 300
#   IN_NODE_WRITABLE  unset, 0 or 1. /src is read-only unless this is 1 (only `make fmt` and a lockfile refresh).
#   IN_NODE_WRITEBACK space-separated relative files/dirs copied from /tmp/app back to /src after the run
#                     (needs IN_NODE_WRITABLE=1, else exit 2).
#   NODE_NATIVE       unset, 0 or 1 (anything else exits 2). 1 skips docker: already inside a node 26 image.
# Repo data used here is validated, then passed as ARGUMENTS, never pasted into a shell string: the pnpm
# version (packageManager), the image references (image.lock, parsed, never sourced).
set -euo pipefail
die() { echo "in-node: $*" >&2; exit 2; }
case "${NODE_NATIVE-}" in ""|0|1) ;; *) die "NODE_NATIVE must be unset, 0 or 1 (got '${NODE_NATIVE}')" ;; esac
case "${IN_NODE_WRITABLE-}" in ""|0|1) ;; *) die "IN_NODE_WRITABLE must be unset, 0 or 1 (got '${IN_NODE_WRITABLE}')" ;; esac
if [ -n "${IN_NODE_WRITEBACK:-}" ]; then
  [ "${IN_NODE_WRITABLE:-0}" = 1 ] || die "IN_NODE_WRITEBACK needs IN_NODE_WRITABLE=1"
  [[ $IN_NODE_WRITEBACK =~ ^[A-Za-z0-9._\ /-]+$ ]] && [[ $IN_NODE_WRITEBACK != *..* ]] || die "IN_NODE_WRITEBACK holds an unsafe path"
fi
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=gates/image-lock.sh
. "$unit/gates/image-lock.sh"
NODE_IMAGE="$(image_ref "$unit" NODE_IMAGE)"
# packageManager must be exactly pnpm@MAJOR.MINOR.PATCH, optionally +sha512.<hex>; anything else exits 2
# BEFORE the value is used (an earlier version pasted it into `sh -c`, which ran it, on the host with NODE_NATIVE=1).
# package.json is read with a real JSON parser that REFUSES duplicate keys (pnpm takes the LAST duplicate, a
# first-match sed would take the first). The program is a constant; the path is an argument.
command -v python3 >/dev/null || die "python3 is needed to parse package.json strictly"
pm_raw="$(python3 -c '
import json, sys
def no_dupes(pairs):
    keys = [k for k, _ in pairs]
    if len(keys) != len(set(keys)):
        raise ValueError("duplicate key " + repr(sorted({k for k in keys if keys.count(k) > 1})[0]))
    return dict(pairs)
try:
    data = json.load(open(sys.argv[1]), object_pairs_hook=no_dupes)
except Exception as error:
    sys.stderr.write("in-node: package.json: %s\n" % error)
    sys.exit(2)
pm = data.get("packageManager") if isinstance(data, dict) else None
print(pm if isinstance(pm, str) else "")
' "$unit/package.json")" || exit 2
case "$pm_raw" in pnpm@*) pm="${pm_raw#pnpm@}" ;; *) die "package.json packageManager is not pnpm@MAJOR.MINOR.PATCH" ;; esac
pnpm_version="${pm%%+*}"
suffix="${pm#"$pnpm_version"}"
[[ $pnpm_version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "package.json packageManager is not pnpm@MAJOR.MINOR.PATCH"
[ -z "$suffix" ] || [[ $suffix =~ ^\+sha512\.[0-9a-f]+$ ]] || die "package.json packageManager has an invalid +sha512 suffix"
[ "${IN_NODE_DRY:-}" != 1 ] || exit 0   # validation only (selftest)

if [ "${NODE_NATIVE:-}" = 1 ]; then
  cd "$unit" && exec sh -c 'v="$1"; shift; npm install --prefix /tmp/tool --ignore-scripts --no-audit --no-fund --loglevel=error "pnpm@$v" >/dev/null && export PATH=/tmp/tool/node_modules/.bin:$PATH && exec "$@"' sh "$pnpm_version" "$@"
fi
boot='set -e; v="$1"; shift
mkdir -p /tmp/app && (cd /src && tar --exclude=./node_modules --exclude=./.git -cf - .) | tar -mxf - -C /tmp/app && cd /tmp/app
npm install --prefix /tmp/tool --ignore-scripts --no-audit --no-fund --loglevel=error "pnpm@$v" >/dev/null
export PATH=/tmp/tool/node_modules/.bin:$PATH
rc=0; "$@" || rc=$?
for p in ${IN_NODE_WRITEBACK:-}; do if [ -d "/tmp/app/$p" ]; then cp -R "/tmp/app/$p/." "/src/$p/"; else cp "/tmp/app/$p" "/src/$p"; fi; done
exit $rc'
src_mount="$unit:/src:ro"; [ "${IN_NODE_WRITABLE:-0}" != 1 ] || src_mount="$unit:/src"
name="${IN_NODE_NAME:-in-node-$$}"
cidd="$(mktemp -d "${TMPDIR:-/tmp}/in-node.XXXXXX")"
cleanup() {
  if [ -s "$cidd/cid" ]; then
    local id
    id="$(cat "$cidd/cid" 2>/dev/null)" || id=""
    # a container id is exactly one line of 64 lowercase hex digits: anything else (garbage, two lines) removes nothing
    if [[ $id =~ ^[0-9a-f]{64}$ ]]; then docker rm -f "$id" >/dev/null 2>&1 || true; fi
  fi
  rm -rf "$cidd"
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
rc=0
run_fg timeout "${IN_NODE_TIMEOUT:-300}" docker run --rm --init --cpus 1 --memory 1g --pids-limit 800 --user "$(id -u):$(id -g)" \
  -e HOME=/tmp -e CI=true -e npm_config_ignore_pnpmfile=true ${IN_NODE_WRITEBACK:+-e IN_NODE_WRITEBACK} --cidfile "$cidd/cid" --name "$name" \
  -v "$src_mount" -w /src "$NODE_IMAGE" sh -c "$boot" sh "$pnpm_version" "$@" || rc=$?
exit "$rc"
