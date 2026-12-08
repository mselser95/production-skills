#!/usr/bin/env bash
# Run a command inside the pinned Python image (gates/image.lock PYTHON_IMAGE), on the unit's LOCKED environment:
#   gates/in-python.sh uv run pytest -q          gates/in-python.sh sh -c 'uv run ruff check && uv run mypy'
# Two containers, both non-root, with --init, --cpus 2, 3 GiB, 512 pids and a hard timeout, over a scratch COPY of the unit
# (the unit itself is never written; .venv, caches and .git are not copied):
#   1. dependency step, network ON: installs uv from ci/uv-requirements.txt (--require-hashes, wheels only), then
#      `uv sync --locked` (a stale uv.lock fails; nothing is re-resolved);
#   2. gate step, --network none (UV_OFFLINE=1): runs the command against that environment.
#   IN_PYTHON_NAME     container name prefix (the two containers are NAME-sync and NAME-run), default in-python-$$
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
name="${IN_PYTHON_NAME:-in-python-$$}"
work="$(mktemp -d "${TMPDIR:-/tmp}/in-python.XXXXXX")"
mkdir "$work/app" "$work/tool"
trap 'rm -rf "$work"' EXIT
(cd "$unit" && tar --exclude=./.venv --exclude=./.git --exclude='__pycache__' --exclude=./.mypy_cache --exclude=./.ruff_cache \
  --exclude=./.pytest_cache --exclude=./.hypothesis -cf - .) | tar -xf - -C "$work/app"
chmod -R u+rwX "$work"
limits=(--rm --init --cpus 2 --memory 3g --pids-limit 512 --user "$(id -u):$(id -g)" -e HOME=/tmp -e CI=true
  -e UV_LOCKED=1 -e UV_PYTHON_DOWNLOADS=never -e UV_CACHE_DIR=/tmp/uvcache -e UV_LINK_MODE=copy
  -e PYTHONDONTWRITEBYTECODE=1 -v "$work:/w" -w /w/app)
tool='export PATH=/w/tool/bin:$PATH PYTHONPATH=/w/tool;'
timeout "${IN_PYTHON_SYNC_TIMEOUT:-300}" docker run "${limits[@]}" --name "$name-sync" "$image" sh -c \
  "set -e; pip install --quiet --disable-pip-version-check --target /w/tool --require-hashes --only-binary=:all: -r ci/uv-requirements.txt; $tool uv sync --locked"
rc=0
timeout "${IN_PYTHON_TIMEOUT:-110}" docker run "${limits[@]}" --network none -e UV_OFFLINE=1 --name "$name-run" "$image" \
  sh -c "$tool exec \"\$@\"" sh "$@" || rc=$?
exit "$rc"
