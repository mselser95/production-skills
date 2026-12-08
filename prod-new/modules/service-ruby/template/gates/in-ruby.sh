#!/usr/bin/env bash
# Run a command inside the pinned Ruby build image (image.lock RUBY_BUILD_IMAGE). The unit is mounted
# READ-ONLY at /src and copied (without vendor/, coverage/) to /tmp/app, where the command runs.
# Limits: 2 cpus, 2 GiB, 800 pids, non-root, all capabilities dropped, init as PID 1, hard timeout.
#   IN_RUBY_NAME     container name (a label for humans only: the exit trap, also INT and TERM, `docker rm -f`s the container THIS run
#                    created BY ID from --cidfile, never by name: `timeout` kills only the docker CLIENT, and a name may belong to
#                    someone else's container)
#   IN_RUBY_TIMEOUT  seconds, default 900 (a COLD gem install needs several minutes; a warm run takes about a minute)
#   IN_RUBY_NETWORK  bridge (default) or none. `none` proves lint, types and tests need no network.
#   IN_RUBY_GEMS     the gem cache, kept between runs so a second run needs no network. A name (default
#                    svc-ruby-gems-<sha256 of the image reference and Gemfile.lock>, so a CHANGED LOCK is always a COLD install
#                    that Bundler verifies against the lock's CHECKSUMS; old volumes: docker volume rm) is a docker NAMED VOLUME: a bind mount of a macOS directory failed a
#                    native-extension install ("Operation not permitted" on install -m 0755 ... .so). An absolute
#                    path is a bind mount, for CI caches that must live in the workspace.
#   IN_RUBY_ADVISORY host directory holding the ruby-advisory-db checkout (mounted at /advisory, exported as ADVISORY_DB).
#   RUBY_NATIVE      unset, 0 or 1 (anything else exits 2). 1 skips docker: already inside a Ruby 4.0 image.
# Repo data (image.lock) is validated, then passed as ARGUMENTS, never pasted into a shell string.
set -euo pipefail
die() { echo "in-ruby: $*" >&2; exit 2; }
case "${RUBY_NATIVE-}" in ""|0|1) ;; *) die "RUBY_NATIVE must be unset, 0 or 1 (got '${RUBY_NATIVE}')" ;; esac
case "${IN_RUBY_NETWORK-bridge}" in bridge|none) ;; *) die "IN_RUBY_NETWORK must be bridge or none" ;; esac
[ "$#" -ge 1 ] || die "usage: in-ruby.sh <command> [args...]"
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# ENVIRONMENT IS CONFIGURATION for Ruby tools (RUBYOPT, RUBYLIB, BUNDLE_*, GEM_HOME, GEM_PATH ...). Every command runs
# under `env -i` with an explicit allowlist: PATH, HOME, LANG, TMPDIR, BUNDLE_PATH (the install directory the
# gate itself chooses) and BUNDLE_FROZEN=true (the official image sets BUNDLE_APP_CONFIG, which hides .bundle/config:
# a bare `docker run ... bundle exec` is NOT frozen and silently re-resolves a drifted lock; through this script it fails). Everything else, including a hostile RUBYOPT or BUNDLE_WITHOUT, is cleared.
if [ "${RUBY_NATIVE-0}" = 1 ]; then
  bp="${IN_RUBY_GEMS:-$unit/vendor/bundle}"
  cd "$unit" && exec env -i PATH="$PATH" HOME="${HOME:-/tmp}" LANG=C.UTF-8 BUNDLE_FROZEN=true BUNDLE_VERSION=system TMPDIR="${TMPDIR:-/tmp}" BUNDLE_PATH="$bp" ADVISORY_DB="${IN_RUBY_ADVISORY:-}" "$@"
fi
# shellcheck source=gates/image-lock.sh disable=SC1091
. "$unit/gates/image-lock.sh"
image="$(image_ref "$unit" RUBY_BUILD_IMAGE)"
bundler_v="$(sed -n 's/^BUNDLER_VERSION=//p' "$unit/image.lock")"
[[ $bundler_v =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "image.lock has no BUNDLER_VERSION=X.Y.Z"
name="${IN_RUBY_NAME:-svc-ruby-gate-$$}"
[[ $name =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || die "IN_RUBY_NAME is not a safe container name"
args=(run --rm --name "$name" --init --cpus 2 --memory 2g --pids-limit 800 --user 1000:1000
  --read-only --cap-drop ALL --security-opt no-new-privileges --network "${IN_RUBY_NETWORK:-bridge}"
  --tmpfs "/tmp:exec,mode=1777,size=1g" -e HOME=/tmp/home -e "SVC_BUNDLER_VERSION=$bundler_v" -v "$unit:/src:ro" -w /tmp)
hasher() { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi; }
lockkey="$({ printf %s "$image"; cat "$unit/Gemfile.lock"; } | hasher | cut -c1-20)"
gems="${IN_RUBY_GEMS:-svc-ruby-gems-$lockkey}"
case "$gems" in
  /*) mkdir -p "$gems" ;;
  *) [[ $gems =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || die "IN_RUBY_GEMS is neither an absolute path nor a safe volume name" ;;
esac
args+=(-v "$gems:/usr/local/bundle" -e BUNDLE_PATH=/usr/local/bundle)
if [ -n "${IN_RUBY_ADVISORY:-}" ]; then
  mkdir -p "$IN_RUBY_ADVISORY"
  args+=(-v "$IN_RUBY_ADVISORY:/advisory" -e ADVISORY_DB=/advisory)
fi
# shellcheck disable=SC2016
prep='ruby -e "require %q(bundler); abort %Q(bundler #{Bundler::VERSION} is not the pinned #{ENV.fetch(%q(SVC_BUNDLER_VERSION))}) unless Bundler::VERSION == ENV.fetch(%q(SVC_BUNDLER_VERSION))" && mkdir -p /tmp/home /tmp/app && cd /src && tar --exclude=./vendor --exclude=./coverage --exclude=./.git -cf - . | tar -xf - -C /tmp/app && cd /tmp/app && exec env -i PATH="$PATH" HOME=/tmp/home LANG=C.UTF-8 BUNDLE_FROZEN=true BUNDLE_VERSION=system TMPDIR=/tmp BUNDLE_PATH="$BUNDLE_PATH" ADVISORY_DB="${ADVISORY_DB:-}" "$@"'
# Remove only the container THIS invocation created: by the id the runtime wrote to --cidfile (only after the create succeeded), never by
# name. The cidfile lives in a private mktemp directory that no container mounts (code in the container can write to the mounted unit,
# gem cache and advisory directory, not here) and its content must be exactly one line of 64 lowercase hex digits before `docker rm -f`.
# The trap never changes the exit code; $cidd is this script's own mktemp path.
cidd="$(mktemp -d "${TMPDIR:-/tmp}/in-ruby-cid.XXXXXX")"
rm_created() { # <cidfile>: remove the container THIS run created, by the id the runtime wrote there
  local id
  id="$(cat "$1" 2>/dev/null)" || return 0
  if [[ $id =~ ^[0-9a-f]{64}$ ]]; then docker rm -f "$id" >/dev/null 2>&1 || true; fi
}
cleanup() {
  [ ! -s "$cidd/cid" ] || rm_created "$cidd/cid"
  rm -rf "$cidd" 2>/dev/null || true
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
cidreal="$(cd "$cidd" && pwd -P)"
for m in "$unit" "$gems" "${IN_RUBY_ADVISORY:-}"; do
  [ -d "$m" ] || continue   # a named volume is not a host path
  case "$cidreal/" in "$(cd "$m" && pwd -P)"/*) die "TMPDIR is inside a mounted directory ($m); the cidfile would be writable from the container" ;; esac
done
args+=(--cidfile "$cidd/cid")
rc=0
run_fg timeout "${IN_RUBY_TIMEOUT:-900}" docker "${args[@]}" "$image" sh -c "$prep" in-ruby "$@" || rc=$?
exit "$rc"
