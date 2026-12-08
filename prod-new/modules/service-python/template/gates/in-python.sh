#!/usr/bin/env bash
# Run a command inside the pinned Python image (gates/image.lock PYTHON_IMAGE), on the unit's LOCKED environment:
#   gates/in-python.sh uv run pytest -q          gates/in-python.sh sh -c 'uv run ruff check && uv run mypy'
# Two containers, both non-root, with --init, --cpus 2, 3 GiB, 512 pids and a hard timeout, over a scratch COPY of the unit
# (the unit itself is never written; .venv, caches and .git are not copied):
#   1. dependency step, network ON: installs uv from ci/uv-requirements.txt (--require-hashes, wheels only), then
#      `uv sync --locked --no-build` (a stale uv.lock fails; nothing is re-resolved; `--no-build` refuses every sdist build, so no
#      dependency runs a build backend with the network on: every locked package must have a wheel; the project itself still builds);
#   2. gate step, --network none (UV_OFFLINE=1): runs the command against that environment.
#   IN_PYTHON_NAME     container name prefix (NAME-<pid>-sync and NAME-<pid>-run; for humans only). The exit trap (also INT/TERM)
#                      `docker rm -f`s each container BY ID from --cidfile, only if this run created it: `timeout` kills only the docker
#                      CLIENT, and a name may belong to someone else's container, so it is never removed by name.
#   IN_PYTHON_TIMEOUT  seconds per step, default 110 (the dependency step is bounded by IN_PYTHON_SYNC_TIMEOUT, default 300)
#   IN_PYTHON_DRY      1 = validate image.lock and exit 0 (selftest)
# The image reference is repo data: validated, then passed as an ARGUMENT, never pasted into a shell string.
set -euo pipefail
die() { echo "in-python: $*" >&2; exit 2; }
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
lock="$unit/gates/image.lock"
[ -f "$lock" ] || die "gates/image.lock is missing"
image=""; n=0
while IFS= read -r line; do
  case "$line" in PYTHON_IMAGE=*) image="${line#PYTHON_IMAGE=}"; n=$((n + 1)) ;; esac
done <"$lock"
[ "$n" = 1 ] || die "gates/image.lock needs exactly one PYTHON_IMAGE line (found $n)"
[[ $image =~ ^python:[0-9]+\.[0-9]+-[a-z0-9.-]+@sha256:[0-9a-f]{64}$ ]] || die "PYTHON_IMAGE is not python:X.Y-<variant>@sha256:<64 hex> (a tag without a digest is refused)"
[ "${IN_PYTHON_DRY:-}" != 1 ] || exit 0
[ "$#" -gt 0 ] || die "usage: gates/in-python.sh <command> [args...]"
command -v docker >/dev/null || die "docker is needed"
name="${IN_PYTHON_NAME:-in-python}-$$"
work="$(mktemp -d "${TMPDIR:-/tmp}/in-python.XXXXXX")"
mkdir "$work/app" "$work/tool"
# the cidfiles live in their OWN private directory, never mounted: code inside a container can write to $work (it is mounted rw) but not here
cidd="$(mktemp -d "${TMPDIR:-/tmp}/in-python-cid.XXXXXX")"
# Remove only what THIS invocation created: by container id from --cidfile (the runtime writes it only after it created the container),
# never by name (a name can belong to someone else's container). $work and $cidd are this script's own mktemp directories.
rm_created() { # <cidfile>: remove the container THIS run created, by the id the runtime wrote there
  local id
  id="$(cat "$1" 2>/dev/null)" || return 0
  # a container id is exactly one line of 64 lowercase hex digits: anything else (garbage, two lines) removes nothing
  if [[ $id =~ ^[0-9a-f]{64}$ ]]; then docker rm -f "$id" >/dev/null 2>&1 || true; fi
}
cleanup() {
  [ ! -s "$cidd/sync.cid" ] || rm_created "$cidd/sync.cid"
  [ ! -s "$cidd/run.cid" ] || rm_created "$cidd/run.cid"
  rm -rf "$work" "$cidd"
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
(cd "$unit" && tar --exclude=./.venv --exclude=./.git --exclude='__pycache__' --exclude=./.mypy_cache --exclude=./.ruff_cache \
  --exclude=./.pytest_cache --exclude=./.hypothesis -cf - .) | tar -xf - -C "$work/app"
chmod -R u+rwX "$work"
limits=(--rm --init --cpus 2 --memory 3g --pids-limit 512 --user "$(id -u):$(id -g)" -e HOME=/tmp -e CI=true
  -e UV_LOCKED=1 -e UV_PYTHON_DOWNLOADS=never -e UV_CACHE_DIR=/tmp/uvcache -e UV_LINK_MODE=copy
  -e PYTHONDONTWRITEBYTECODE=1 -v "$work:/w" -w /w/app)
tool='export PATH=/w/tool/bin:$PATH PYTHONPATH=/w/tool;'
run_fg timeout "${IN_PYTHON_SYNC_TIMEOUT:-300}" docker run "${limits[@]}" --cidfile "$cidd/sync.cid" --name "$name-sync" "$image" sh -c \
  "set -e; pip install --quiet --disable-pip-version-check --target /w/tool --require-hashes --only-binary=:all: -r ci/uv-requirements.txt; $tool uv sync --locked --no-build"
rc=0
run_fg timeout "${IN_PYTHON_TIMEOUT:-110}" docker run "${limits[@]}" --network none -e UV_OFFLINE=1 --cidfile "$cidd/run.cid" --name "$name-run" "$image" \
  sh -c "$tool exec \"\$@\"" sh "$@" || rc=$?
exit "$rc"
