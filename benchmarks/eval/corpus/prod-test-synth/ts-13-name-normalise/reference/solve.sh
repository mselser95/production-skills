#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the workdir is never written: the answer is text)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
export PYTHONDONTWRITEBYTECODE=1
python3 -I -B "$here/../../_lib/pack.py" "$here" >"$2"
