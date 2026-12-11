#!/usr/bin/env bash
# usage: grade.sh <workdir> <agent-output-file>
set -u
[ "$#" -eq 2 ] || { echo "usage: grade.sh <workdir> <agent-output-file>" >&2; exit 2; }
[ -f "$2" ] || { echo "grade: no output file" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
exec python3 -I -B "$here/../_lib/grade_impl.py" "$1" "$2" "$here" --mode implement --allowed shop/orderline.py,tests/test_orderline.py --hidden hidden --branches bad_format,out_of_range
