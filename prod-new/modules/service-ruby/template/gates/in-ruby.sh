#!/usr/bin/env bash
# Run a command inside the pinned Ruby build image (image.lock RUBY_BUILD_IMAGE). The unit is mounted
# READ-ONLY at /src and copied (without vendor/, coverage/) to /tmp/app, where the command runs.
# Limits: 2 cpus, 2 GiB, 800 pids, non-root, all capabilities dropped, init as PID 1, hard timeout.
#   IN_RUBY_NAME     container name (so a caller can remove exactly its own container)
#   IN_RUBY_TIMEOUT  seconds, default 300
#   IN_RUBY_NETWORK  bridge (default) or none. `none` proves lint, types and tests need no network.
#   IN_RUBY_GEMS     host directory used as the gem install path (BUNDLE_PATH), kept between runs; without it
#                    every run installs from the lock into an empty directory.
#   RUBY_NATIVE      unset, 0 or 1 (anything else exits 2). 1 skips docker: already inside a Ruby 4.0 image.
# Repo data (image.lock) is validated, then passed as ARGUMENTS, never pasted into a shell string.
set -euo pipefail
die() { echo "in-ruby: $*" >&2; exit 2; }
case "${RUBY_NATIVE-}" in ""|0|1) ;; *) die "RUBY_NATIVE must be unset, 0 or 1 (got '${RUBY_NATIVE}')" ;; esac
case "${IN_RUBY_NETWORK-bridge}" in bridge|none) ;; *) die "IN_RUBY_NETWORK must be bridge or none" ;; esac
[ "$#" -ge 1 ] || die "usage: in-ruby.sh <command> [args...]"
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [ "${RUBY_NATIVE-0}" = 1 ]; then
  [ -n "${IN_RUBY_GEMS:-}" ] && export BUNDLE_PATH="$IN_RUBY_GEMS"
  cd "$unit" && exec "$@"
fi
# shellcheck source=gates/image-lock.sh disable=SC1091
. "$unit/gates/image-lock.sh"
image="$(image_ref "$unit" RUBY_BUILD_IMAGE)"
name="${IN_RUBY_NAME:-svc-ruby-gate-$$}"
[[ $name =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || die "IN_RUBY_NAME is not a safe container name"
args=(run --rm --name "$name" --init --cpus 2 --memory 2g --pids-limit 800 --user 1000:1000
  --cap-drop ALL --security-opt no-new-privileges --network "${IN_RUBY_NETWORK:-bridge}"
  --tmpfs "/tmp:exec,mode=1777,size=1g" -e HOME=/tmp/home -v "$unit:/src:ro" -w /tmp)
if [ -n "${IN_RUBY_GEMS:-}" ]; then
  mkdir -p "$IN_RUBY_GEMS"
  args+=(-v "$IN_RUBY_GEMS:/gems" -e BUNDLE_PATH=/gems)
else
  args+=(-e BUNDLE_PATH=/tmp/app/vendor/bundle)
fi
prep='mkdir -p /tmp/home /tmp/app && cd /src && tar --exclude=./vendor --exclude=./coverage --exclude=./.git -cf - . | tar -xf - -C /tmp/app && cd /tmp/app && exec "$@"'
exec timeout "${IN_RUBY_TIMEOUT:-300}" docker "${args[@]}" "$image" sh -c "$prep" in-ruby "$@"
