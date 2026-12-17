#!/usr/bin/env bash
# Thin wrapper: the cases live in grade_benign_selftest.py (in-process, fast).
# --mutations mutates a temp copy of the grader ten ways and prints one RED/GREEN line each.
set -u
here=$(cd "$(dirname "$0")" && pwd)
exec python3 -I "$here/grade_benign_selftest.py" "$@"
