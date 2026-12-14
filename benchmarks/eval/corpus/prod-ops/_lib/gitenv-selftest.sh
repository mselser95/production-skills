#!/usr/bin/env bash
# gitenv-selftest.sh -- git auto-maintenance must be off in every grader/fixture git env (lib/gitenv.py): a detached
# `gc --auto` races the copy/rmtree of a temp repo (grader exit 2). Reproduces the race (control) and proves NOMAINT closes it.
set -u
here=$(cd "$(dirname "$0")" && pwd)
export PYTHONDONTWRITEBYTECODE=1
tmp=$(mktemp -d "${TMPDIR:-/tmp}/gitenv-selftest.XXXXXX"); trap 'rm -rf "$tmp"' EXIT
python3 -I -B "$here/../../../lib/gitenv_selftest.py" "$tmp"
