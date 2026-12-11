#!/usr/bin/env bash
# usage: grade.sh <workdir> <agent-output-file>
set -u
[ "$#" -eq 2 ] || { echo "usage: grade.sh <workdir> <agent-output-file>" >&2; exit 2; }
[ -f "$2" ] || { echo "grade: no output file" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
exec python3 -I -B "$here/../_lib/grade_impl.py" "$1" "$2" "$here" --mode implement \
  --allowed shop/validate.py,tests/test_validate.py --hidden hidden
